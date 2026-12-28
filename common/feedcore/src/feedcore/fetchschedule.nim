## Pure scheduling/backoff logic and per-cycle result merging: no I/O, driven
## entirely by FeedState (see model.nim) and FeedResult data.

import std/[times, strutils, tables, sets, math, random]
import ./types
import ./feedbody
import ./identity

const
  DefaultNotFoundThreshold* = 8
  DefaultMaxIntervalSec*    = 86400 # longest gap between polls of a quiet feed unless the client says otherwise
  NoChangeGrowthFactor      = 1.5
  ErrorGrowthFactor         = 2.0
  MaxErrorBackoffSec*       = 6 * 3600

proc isDue*(state: FeedState, now: Time, bypassSchedule, bypassDisabled: bool): bool =
  if state.disabled and not bypassDisabled:
    return false
  if bypassSchedule:
    return true
  now >= state.nextEligibleCheck

proc backoffCapSec(baseIntervalSec, maxIntervalSec: int): int =
  ## The longest gap quiet-feed backoff may reach (0 = DefaultMaxIntervalSec); never below the base.
  max(if maxIntervalSec > 0: maxIntervalSec else: DefaultMaxIntervalSec, baseIntervalSec)

proc computeNextCheck*(state: FeedState, baseIntervalSec: int, now: Time, maxIntervalSec = 0): Time =
  ## Geometric growth on consecutiveNoChangeCount, capped at the client's maximum interval (never
  ## below the base). Count 0 yields exactly `now + baseIntervalSec`.
  let cappedSec = min(baseIntervalSec.float * pow(NoChangeGrowthFactor, state.consecutiveNoChangeCount.float),
                      backoffCapSec(baseIntervalSec, maxIntervalSec).float)
  now + initDuration(seconds = int(cappedSec))

proc nextNoChangeCount*(count, baseIntervalSec, maxIntervalSec: int, hasNewItems: bool): int =
  ## A poll with new items steps the backoff back by one growth step (not to the base); a quiet poll
  ## steps it up, but never past the step that reaches the cap -- otherwise a feed that was quiet for
  ## months would need as many new items to get out of the cap again.
  let capSec = backoffCapSec(baseIntervalSec, maxIntervalSec)
  let stepsToCap = if baseIntervalSec >= capSec: 0
                   else: int(ceil(ln(capSec / max(baseIntervalSec, 1)) / ln(NoChangeGrowthFactor)))
  if hasNewItems: max(min(count, stepsToCap) - 1, 0)   # an old, too-high stored count is clamped first
  else: min(count + 1, stepsToCap)

proc withJitter*(next, now: Time, percent: int, seed: int64): Time =
  ## Moves `next` by a random share of its distance from `now`, within +-percent (0 = unchanged), so
  ## feeds that became due together (startup, refresh-all, one shared interval) drift apart instead
  ## of being fetched in lock-step every cycle. `seed` makes it reproducible (the caller passes e.g.
  ## a hash of the feed URL and the cycle time).
  let waitSec = (next - now).inSeconds
  if percent <= 0 or waitSec <= 0: return next
  var jitterRandom = initRand(seed)
  let factor = (jitterRandom.rand(2.0) - 1.0) * percent.float / 100.0
  now + initDuration(seconds = int64(waitSec.float * (1.0 + factor)))

proc computeErrorBackoffSec*(state: FeedState, baseIntervalSec: int, firstRetryAtBase = false): int =
  ## Doubles per consecutive error, capped at MaxErrorBackoffSec -- but never
  ## below the feed's own interval, so a long per-feed interval is not retried
  ## sooner after an error than after a success. The cap is applied in float
  ## space: a long outage makes pow() huge, and converting that to int first
  ## overflows (negative result = "check again right now").
  ## `firstRetryAtBase`: the first failure is retried after the plain interval and doubling starts with
  ## the second -- for transient transport failures (DNS, connect, timeout), which are not the
  ## server's doing.
  let minimumSec = max(baseIntervalSec, 0)
  let grownSec = min(baseIntervalSec.float * pow(ErrorGrowthFactor, max(state.consecutiveErrorCount - (if firstRetryAtBase: 1 else: 0), 0).float),
                  MaxErrorBackoffSec.float)
  max(int(grownSec), minimumSec)

proc parseRetryAfter*(retryAfterHeader: string, now: Time = getTime()): int =
  ## Returns delay in seconds, or -1 if unparseable/absent. Handles both the
  ## common delta-seconds form ("120") and the HTTP-date form (reusing
  ## PublishedDateFormats, which already includes an RFC1123-shaped entry).
  let trimmed = retryAfterHeader.strip()
  if trimmed.len == 0:
    return -1
  try:
    return parseInt(trimmed)
  except ValueError:
    discard
  for dateFormat in PublishedDateFormats:
    try:
      let retryTime = trimmed.parse(dateFormat, utc()).toTime()
      let secondsUntil = (retryTime - now).inSeconds
      return (if secondsUntil > 0: secondsUntil.int else: 0)
    except CatchableError:
      discard
  -1

proc serverIntervalHint*(headers: Table[string, string], ttlMinutes: int, now: Time): int =
  ## The poll interval (seconds, at most MaxServerHintSec) the server asks for: the larger of the
  ## channel's <ttl> and the response's Cache-Control max-age / Expires. 0 = no request. A response
  ## marked no-cache/no-store carries no freshness lifetime, so only <ttl> counts then.
  var intervalHintSec = max(ttlMinutes, 0) * 60
  var isCacheable = true
  var maxAgeSec = -1
  for rawDirective in headers.getOrDefault("cache-control", "").toLowerAscii().split(','):
    let directive = rawDirective.strip()
    if directive in ["no-cache", "no-store"]: isCacheable = false
    elif directive.startsWith("max-age="):
      try: maxAgeSec = parseInt(directive[8 .. ^1].strip(chars = {'"', ' '}))
      except ValueError: discard
  if isCacheable:
    if maxAgeSec >= 0: intervalHintSec = max(intervalHintSec, maxAgeSec)
    elif headers.getOrDefault("expires", "").len > 0:
      let expiresTime = parsePublished(headers["expires"])
      if expiresTime.toUnix() > 0: intervalHintSec = max(intervalHintSec, int(min((expiresTime - now).inSeconds, int64(MaxServerHintSec))))
  clamp(intervalHintSec, 0, MaxServerHintSec)

proc bodyHashOf*(body: string, salt: int): uint64 =
  ## 64-bit hash of a response body, eight bytes per step (a byte-wise hash costs as much as parsing
  ## the feed). `salt` goes in too: what a body parses to depends on the item cap, so a changed cap
  ## must not be answered "unchanged". Never 0 (that means "no hash").
  const HashMultiplier = 0x9E3779B97F4A7C15'u64
  var hashState = (uint64(body.len) + uint64(salt) * 0xFF51AFD7ED558CCD'u64) * HashMultiplier
  var bytesHashed = 0
  while bytesHashed + 8 <= body.len:
    var eightBytes: uint64
    copyMem(addr eightBytes, unsafeAddr body[bytesHashed], 8)
    hashState = (hashState xor eightBytes) * HashMultiplier
    hashState = hashState xor (hashState shr 29)
    bytesHashed += 8
  var trailingBytes = 0'u64
  for index in bytesHashed ..< body.len: trailingBytes = (trailingBytes shl 8) or uint64(ord(body[index]))
  hashState = (hashState xor trailingBytes) * HashMultiplier
  hashState = hashState xor (hashState shr 32)
  if hashState == 0: 1'u64 else: hashState

proc buildConditionalHeaders*(state: FeedState, now: Time = getTime()): tuple[etag, lastModified: string] =
  ## The stored validators, or none when Last-Modified lies in the future: such a server (shopblogger.de: the
  ## year 2041, in the ETag too) answers 304 forever, whatever it publishes. One day of slack for wrong clocks.
  if parsePublished(state.lastModified) > now + initDuration(days = 1): ("", "")
  else: (state.etag, state.lastModified)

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
  var freshResultByUrl = initTable[string, FeedResult]()
  for freshResult in fresh:
    freshResultByUrl[freshResult.url] = freshResult
  result = @[]
  for url in allUrls:
    if freshResultByUrl.hasKey(url):
      let freshResult = freshResultByUrl[url]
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
