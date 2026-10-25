## Pure scheduling/backoff logic and per-cycle result merging: no I/O, driven
## entirely by FeedState (see model.nim) and FeedResult data.

import std/[times, strutils, tables, sets, math]
import ../model
import ../tickerlayout
import ../timefmt

const
  DefaultNotFoundThreshold* = 8     # consecutive 404/410s before a feed is disabled
  MaxBackoffMultiplier      = 8.0   # cap "no change" growth at 8x base interval
  NoChangeGrowthFactor      = 1.5   # interval x1.5 per consecutive unchanged poll
  ErrorGrowthFactor         = 2.0   # interval x2 per consecutive failed poll
  MaxErrorBackoffSec*       = 6 * 3600   # error backoff never exceeds 6 hours

proc isDue*(state: FeedState, now: Time, bypassSchedule, bypassDisabled: bool): bool =
  ## Whether the feed should be fetched now. A manual refresh passes the bypass
  ## flags: `bypassSchedule` ignores the backoff time, `bypassDisabled` also retries
  ## feeds that were disabled after repeated 404s.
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

proc computeErrorBackoffSec*(state: FeedState, baseIntervalSec: int): int =
  ## Seconds to wait after a failure: base x 2^consecutiveErrors, capped at MaxErrorBackoffSec.
  min(int(baseIntervalSec.float * pow(ErrorGrowthFactor, state.consecutiveErrorCount.float)), MaxErrorBackoffSec)

proc parseRetryAfter*(headerVal: string, now: Time = getTime()): int =
  ## Returns delay in seconds, or -1 if unparseable/absent. Handles both the
  ## common delta-seconds form ("120") and the HTTP-date form (reusing
  ## the shared feed-date parser, which accepts RFC 1123).
  let trimmed = headerVal.strip()
  if trimmed.len == 0:   # header absent
    return -1
  try:
    return parseInt(trimmed)
  except ValueError:
    discard
  # not a number: try it as a date; a date in the past means "retry now" (0)
  var parsedTime: Time
  if parseDate(trimmed, parsedTime):
    let delta = (parsedTime - now).inSeconds
    return (if delta > 0: delta.int else: 0)
  -1

proc buildConditionalHeaders*(state: FeedState): tuple[etag, lastModified: string] =
  ## Values for If-None-Match / If-Modified-Since ("" = don't send the header).
  (state.etag, state.lastModified)

proc stampFeedUrl*(items: seq[Headline], url: string): seq[Headline] =
  ## Records on each item which configured feed it came from.
  result = items
  for headline in result.mitems:
    headline.feedUrl = url

proc feedHasNewItems*(items: seq[Headline], seenKeys: HashSet[string]): bool =
  ## True if any item's dedup key isn't in `seenKeys` yet (resets the no-change backoff).
  for headline in items:
    if headlineKey(headline) notin seenKeys:
      return true
  false

proc mergeFetchResults*(allUrls: seq[string], fresh: seq[FeedResult],
                         lastGoodItems: var Table[string, seq[Headline]]): seq[FeedResult] =
  ## Produces exactly one FeedResult per `allUrls` entry, every cycle. A
  ## feed that was actually fetched-and-changed this cycle passes through
  ## and updates the cache; a feed that was skipped (not due/disabled),
  ## 304'd, or errored this cycle instead gets its last-known-good items
  ## substituted from the cache -- so a single transient failure (or simply
  ## not being due yet) no longer blanks that feed's headlines off the
  ## ticker.
  # index this cycle's results by URL; feeds not fetched this cycle are simply absent
  var byUrl = initTable[string, FeedResult]()
  for freshResult in fresh:
    byUrl[freshResult.url] = freshResult
  result = @[]
  for url in allUrls:
    if byUrl.hasKey(url):
      let freshResult = byUrl[url]
      if freshResult.ok and not freshResult.notModified:   # genuinely new data: pass through and cache
        lastGoodItems[url] = freshResult.items
        result.add(freshResult)
      else:   # 304 or failure: show the cached items but keep the fresh status/error/state
        let cached = lastGoodItems.getOrDefault(url, @[])
        result.add(FeedResult(url: url, ok: freshResult.ok or cached.len > 0, error: freshResult.error,
                               items: cached, notModified: freshResult.notModified, newState: freshResult.newState))
    else:   # skipped this cycle (not due/disabled): cache only, no state change
      let cached = lastGoodItems.getOrDefault(url, @[])
      result.add(FeedResult(url: url, ok: cached.len > 0, items: cached))

proc withoutConditionalForUncached*(states: Table[string, FeedState], urls: seq[string],
                                    cached: Table[string, seq[Headline]]): Table[string, FeedState] =
  ## Clears ETag/Last-Modified for feeds with no items in memory yet (e.g.
  ## right after a restart): a 304 there would leave the feed blank until it
  ## next changes, so its first fetch must return the full body.
  result = states
  for url in urls:
    if not cached.hasKey(url) and result.hasKey(url):
      result[url].etag = ""
      result[url].lastModified = ""
