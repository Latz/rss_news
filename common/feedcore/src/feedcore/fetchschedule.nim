## Pure scheduling/backoff logic and per-cycle result merging: no I/O, driven
## entirely by FeedState (see model.nim) and FeedResult data.

import std/[times, strutils, tables, sets, math, random]
import ./types
import ./feedbody
import ./identity

const
  DefaultNotFoundThreshold* = 8
  MaxBackoffMultiplier      = 8.0   # cap "no change" growth at 8x base interval
  NoChangeGrowthFactor      = 1.5
  ErrorGrowthFactor         = 2.0
  MaxErrorBackoffSec*       = 6 * 3600

proc isDue*(state: FeedState, now: Time, bypassSchedule, bypassDisabled: bool): bool =
  if state.disabled and not bypassDisabled:
    return false
  if bypassSchedule:
    return true
  now >= state.nextEligibleCheck

proc computeNextCheck*(state: FeedState, baseIntervalSec: int, now: Time): Time =
  ## Geometric growth on consecutiveNoChangeCount, capped at
  ## MaxBackoffMultiplier x the base interval. A state whose
  ## consecutiveNoChangeCount was just reset to 0 (i.e. this poll yielded a
  ## new item) yields exactly `now + baseIntervalSec` -- the reset to base.
  let multiplier = min(pow(NoChangeGrowthFactor, state.consecutiveNoChangeCount.float), MaxBackoffMultiplier)
  now + initDuration(seconds = int(baseIntervalSec.float * multiplier))

proc withJitter*(next, now: Time, percent: int, seed: int64): Time =
  ## Moves `next` by a random share of its distance from `now`, within +-percent (0 = unchanged), so
  ## feeds that became due together (startup, refresh-all, one shared interval) drift apart instead
  ## of being fetched in lock-step every cycle. `seed` makes it reproducible (the caller passes e.g.
  ## a hash of the feed URL and the cycle time).
  let wait = (next - now).inSeconds
  if percent <= 0 or wait <= 0: return next
  var rng = initRand(seed)
  let factor = (rng.rand(2.0) - 1.0) * percent.float / 100.0
  now + initDuration(seconds = int64(wait.float * (1.0 + factor)))

proc computeErrorBackoffSec*(state: FeedState, baseIntervalSec: int, firstRetryAtBase = false): int =
  ## Doubles per consecutive error, capped at MaxErrorBackoffSec -- but never
  ## below the feed's own interval, so a long per-feed interval is not retried
  ## sooner after an error than after a success. The cap is applied in float
  ## space: a long outage makes pow() huge, and converting that to int first
  ## overflows (negative result = "check again right now").
  ## `firstRetryAtBase`: the first failure is retried after the plain interval and doubling starts with
  ## the second -- for transient transport failures (DNS, connect, timeout), which are not the
  ## server's doing.
  let floor = max(baseIntervalSec, 0)
  let grown = min(baseIntervalSec.float * pow(ErrorGrowthFactor, max(state.consecutiveErrorCount - (if firstRetryAtBase: 1 else: 0), 0).float),
                  MaxErrorBackoffSec.float)
  max(int(grown), floor)

proc parseRetryAfter*(headerVal: string, now: Time = getTime()): int =
  ## Returns delay in seconds, or -1 if unparseable/absent. Handles both the
  ## common delta-seconds form ("120") and the HTTP-date form (reusing
  ## PublishedDateFormats, which already includes an RFC1123-shaped entry).
  let trimmed = headerVal.strip()
  if trimmed.len == 0:
    return -1
  try:
    return parseInt(trimmed)
  except ValueError:
    discard
  for fmt in PublishedDateFormats:
    try:
      let parsedTime = trimmed.parse(fmt, utc()).toTime()
      let delta = (parsedTime - now).inSeconds
      return (if delta > 0: delta.int else: 0)
    except CatchableError:
      discard
  -1

proc serverIntervalHint*(headers: Table[string, string], ttlMinutes: int, now: Time): int =
  ## The poll interval (seconds, at most MaxServerHintSec) the server asks for: the larger of the
  ## channel's <ttl> and the response's Cache-Control max-age / Expires. 0 = no request. A response
  ## marked no-cache/no-store carries no freshness lifetime, so only <ttl> counts then.
  var hint = max(ttlMinutes, 0) * 60
  var cacheable = true
  var maxAge = -1
  for directive in headers.getOrDefault("cache-control", "").toLowerAscii().split(','):
    let dir = directive.strip()
    if dir in ["no-cache", "no-store"]: cacheable = false
    elif dir.startsWith("max-age="):
      try: maxAge = parseInt(dir[8 .. ^1].strip(chars = {'"', ' '}))
      except ValueError: discard
  if cacheable:
    if maxAge >= 0: hint = max(hint, maxAge)
    elif headers.getOrDefault("expires", "").len > 0:
      let expires = parsePublished(headers["expires"])
      if expires.toUnix() > 0: hint = max(hint, int(min((expires - now).inSeconds, int64(MaxServerHintSec))))
  clamp(hint, 0, MaxServerHintSec)

proc bodyHashOf*(body: string, salt: int): uint64 =
  ## 64-bit hash of a response body, eight bytes per step (a byte-wise hash costs as much as parsing
  ## the feed). `salt` goes in too: what a body parses to depends on the item cap, so a changed cap
  ## must not be answered "unchanged". Never 0 (that means "no hash").
  const mul = 0x9E3779B97F4A7C15'u64
  var h = (uint64(body.len) + uint64(salt) * 0xFF51AFD7ED558CCD'u64) * mul
  var pos = 0
  while pos + 8 <= body.len:
    var word: uint64
    copyMem(addr word, unsafeAddr body[pos], 8)
    h = (h xor word) * mul
    h = h xor (h shr 29)
    pos += 8
  var tail = 0'u64
  for index in pos ..< body.len: tail = (tail shl 8) or uint64(ord(body[index]))
  h = (h xor tail) * mul
  h = h xor (h shr 32)
  if h == 0: 1'u64 else: h

proc buildConditionalHeaders*(state: FeedState): tuple[etag, lastModified: string] =
  (state.etag, state.lastModified)

proc stampFeedUrl*(items: seq[FeedItem], url: string): seq[FeedItem] =
  result = items
  for headline in result.mitems:
    headline.feedUrl = url

proc feedHasNewItems*(items: seq[FeedItem], seenKeys: HashSet[string]): bool =
  for headline in items:
    if itemKey(headline) notin seenKeys:
      return true
  false

proc mergeFetchResults*(allUrls: seq[string], fresh: seq[FeedResult],
                         lastGoodItems: var Table[string, seq[FeedItem]]): seq[FeedResult] =
  ## Produces exactly one FeedResult per `allUrls` entry, every cycle. A
  ## feed that was actually fetched-and-changed this cycle passes through
  ## and updates the cache; a feed that was skipped (not due/disabled),
  ## 304'd, or errored this cycle instead gets its last-known-good items
  ## substituted from the cache -- so a single transient failure (or simply
  ## not being due yet) no longer blanks that feed's headlines off the
  ## ticker.
  var byUrl = initTable[string, FeedResult]()
  for freshResult in fresh:
    byUrl[freshResult.url] = freshResult
  result = @[]
  for url in allUrls:
    if byUrl.hasKey(url):
      let freshResult = byUrl[url]
      if freshResult.ok and not freshResult.notModified:
        lastGoodItems[url] = freshResult.items
        result.add(freshResult)
      else:
        let cached = lastGoodItems.getOrDefault(url, @[])
        result.add(FeedResult(url: url, ok: freshResult.ok or cached.len > 0, error: freshResult.error,
                               items: cached, notModified: freshResult.notModified, newState: freshResult.newState))
    else:
      let cached = lastGoodItems.getOrDefault(url, @[])
      result.add(FeedResult(url: url, ok: cached.len > 0, items: cached))

proc withoutConditionalForUncached*(states: Table[string, FeedState], urls: seq[string],
                                    cached: Table[string, seq[FeedItem]]): Table[string, FeedState] =
  ## Clears ETag/Last-Modified/body hash for feeds with no items in memory yet (e.g.
  ## right after a restart): a 304 there would leave the feed blank until it
  ## next changes, so its first fetch must return the full body.
  result = states
  for url in urls:
    if not cached.hasKey(url) and result.hasKey(url):
      result[url].etag = ""
      result[url].lastModified = ""
      result[url].bodyHash = 0   # an identical body would be answered "unchanged" just like a 304
