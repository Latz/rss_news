## Fetches and parses RSS/Atom feeds in background threads, handing results
## back via a global channel plus a posted notify message (see fetchAllAsync).
## Each refresh cycle groups the due feeds by host and fans the groups out to
## up to MaxFetchWorkers threads: one slow or hanging host no longer holds up
## the others, while feeds on the same host stay sequential and rate-limited.
##
## HTTP caching (ETag/If-None-Match, Last-Modified/If-Modified-Since, 304
## short-circuiting), adaptive per-feed scheduling, and Retry-After/5xx
## backoff are driven by a FeedState persisted per feed URL (see model.nim
## and config.nim's loadFeedStates/saveFeedStates) -- see fetchThreadProc.

import std/[strutils, xmlparser, xmltree, streams, times, algorithm, sequtils,
            tables, sets, monotimes, math, uri, os]
from winim/lean import HWND, UINT, PostMessageW
import ./model
import ./feedparse
import ./winhttp
import ./charset
import ./tickerlayout

var resultChannel*: Channel[seq[FeedResult]]
resultChannel.open()

type
  FetchPolicy* = object
    timeoutSec*, maxItemsPerFeed*, maxAgeSeconds*: int
    bypassSchedule*: bool  # ignore FeedState.nextEligibleCheck -- fetch every
                           # enabled feed now (startup, settings-saved, manual
                           # refresh)
    bypassDisabled*: bool  # also ignore FeedState.disabled -- the manual
                           # "Refresh" escape hatch, since there's no UI to
                           # otherwise clear a disabled feed
    notFoundThreshold*: int # consecutive 404/410 count that flips disabled=true
    baseIntervalSec*: int   # cfg.refreshIntervalMinutes*60 -- the "1x" anchor
                            # adaptive backoff multiplies/divides from
    userAgent*: string

  FetchArgs = object
    urls:     seq[string]
    states:   Table[string, FeedState]
    seenKeys: HashSet[string]
    policy:   FetchPolicy
    now:      Time # captured once at kickoff (main thread) for deterministic
                   # scheduling math -- separate from the real-time
                   # getMonoTime() calls used for the domain-stagger sleep
    notifyHwnd: HWND # receives notifyMsg once results are in resultChannel
    notifyMsg:  UINT

const PublishedDateFormats = [
  "ddd, dd MMM yyyy HH:mm:ss ZZZ",
  "dd MMM yyyy HH:mm:ss ZZZ",
  "ddd, dd MMM yyyy HH:mm:ss 'GMT'",
  "yyyy-MM-dd'T'HH:mm:sszzz",
  "yyyy-MM-dd'T'HH:mm:ss'Z'",
  "yyyy-MM-dd HH:mm:ss",
]

proc parsePublished*(s: string): Time =
  let trimmed = s.strip()
  if trimmed.len > 0:
    for fmt in PublishedDateFormats:
      try:
        return trimmed.parse(fmt, utc()).toTime()
      except CatchableError:
        discard
  fromUnix(0)

proc withPublishedTime(headlines: seq[Headline]): seq[Headline] =
  result = headlines
  for h in result.mitems:
    h.publishedTime = parsePublished(h.published)

proc newestFirst*(headlines: seq[Headline], maxItems, maxAgeSecs: int): seq[Headline] =
  result = headlines
  result.sort proc(a, b: Headline): int =
    cmp(b.publishedTime.toUnix(), a.publishedTime.toUnix())
  if maxAgeSecs > 0:
    let cutoff = getTime() - initDuration(seconds = maxAgeSecs)
    result = result.filterIt(it.publishedTime >= cutoff)
  if maxItems > 0 and result.len > maxItems:
    result.setLen(maxItems)

proc preRepairXml*(body: string): string =
  ## Escapes a bare '&' that isn't part of a recognized entity reference
  ## (amp/lt/gt/quot/apos, or a numeric &#NNN;/&#xHH; reference) to "&amp;"
  ## -- the single most common real-world malformed-feed issue -- via one
  ## left-to-right scan. A genuine entity is copied through unchanged (and
  ## therefore never double-escaped). Also strips a leading UTF-8 BOM as a
  ## defensive second pass (charset.transcodeToUtf8 should already have
  ## handled this, but this keeps preRepairXml safe to call standalone).
  var s = body
  if s.len >= 3 and s[0] == '\xEF' and s[1] == '\xBB' and s[2] == '\xBF':
    s = s[3 .. ^1]
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if s[i] == '&':
      let lookaheadEnd = min(i + 11, s.len)
      var isEntity = false
      let j = i + 1
      if j < s.len and s[j] == '#':
        var k = j + 1
        if k < s.len and (s[k] == 'x' or s[k] == 'X'):
          inc k
          let hexStart = k
          while k < lookaheadEnd and s[k] in HexDigits:
            inc k
          if k > hexStart and k < s.len and s[k] == ';':
            isEntity = true
        else:
          let decStart = k
          while k < lookaheadEnd and s[k].isDigit():
            inc k
          if k > decStart and k < s.len and s[k] == ';':
            isEntity = true
      elif j < s.len:
        var k = j
        while k < lookaheadEnd and s[k].isAlphaAscii():
          inc k
        if k > j and k < s.len and s[k] == ';' and s[j ..< k] in ["amp", "lt", "gt", "quot", "apos"]:
          isEntity = true
      if isEntity:
        result.add('&')
      else:
        result.add("&amp;")
      inc i
    else:
      result.add(s[i])
      inc i

proc parseFeedBody*(body: string, maxItems, maxAgeSecs: int): tuple[items: seq[Headline], ok: bool, error: string] =
  var root: XmlNode
  try:
    root = parseXML(newStringStream(preRepairXml(body)))
  except CatchableError as e:
    return (@[], false, "invalid XML: " & e.msg.splitLines()[0])

  let channel = root.child("channel")
  if channel != nil:
    if channel.child("title") == nil or channel.child("link") == nil or
       channel.child("description") == nil:
      return (@[], false, "malformed RSS: missing title/link/description")
    try:
      let items = parseRssHeadlines(channel).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "RSS parse error: " & e.msg.splitLines()[0])

  if root.tag == "feed":
    if root.child("id") == nil or root.child("title") == nil or root.child("updated") == nil:
      return (@[], false, "malformed Atom: missing id/title/updated")
    try:
      let items = parseAtomHeadlines(root).withPublishedTime()
      return (newestFirst(items, maxItems, maxAgeSecs), true, "")
    except CatchableError as e:
      return (@[], false, "Atom parse error: " & e.msg.splitLines()[0])

  return (@[], false, "unrecognized feed format (root: <" & root.tag & ">)")

# -- Scheduling / backoff -----------------------------------------------

const
  DefaultNotFoundThreshold* = 8
  MaxBackoffMultiplier      = 8.0   # cap "no change" growth at 8x base interval
  NoChangeGrowthFactor      = 1.5
  ErrorGrowthFactor         = 2.0
  MaxErrorBackoffSec        = 6 * 3600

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
  let mult = min(pow(NoChangeGrowthFactor, state.consecutiveNoChangeCount.float), MaxBackoffMultiplier)
  now + initDuration(seconds = int(baseIntervalSec.float * mult))

proc computeErrorBackoffSec*(state: FeedState, baseIntervalSec: int): int =
  min(int(baseIntervalSec.float * pow(ErrorGrowthFactor, state.consecutiveErrorCount.float)), MaxErrorBackoffSec)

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
      let t = trimmed.parse(fmt, utc()).toTime()
      let delta = (t - now).inSeconds
      return (if delta > 0: delta.int else: 0)
    except CatchableError:
      discard
  -1

proc buildConditionalHeaders*(state: FeedState): tuple[etag, lastModified: string] =
  (state.etag, state.lastModified)

proc stampFeedUrl*(items: seq[Headline], url: string): seq[Headline] =
  result = items
  for h in result.mitems:
    h.feedUrl = url

proc feedHasNewItems*(items: seq[Headline], seenKeys: HashSet[string]): bool =
  for h in items:
    if headlineKey(h) notin seenKeys:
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
  var byUrl = initTable[string, FeedResult]()
  for r in fresh:
    byUrl[r.url] = r
  result = @[]
  for url in allUrls:
    if byUrl.hasKey(url):
      let r = byUrl[url]
      if r.ok and not r.notModified:
        lastGoodItems[url] = r.items
        result.add(r)
      else:
        let cached = lastGoodItems.getOrDefault(url, @[])
        result.add(FeedResult(url: url, ok: r.ok or cached.len > 0, error: r.error,
                               items: cached, notModified: r.notModified, newState: r.newState))
    else:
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

# -- Fetch thread ---------------------------------------------------------

const
  SameHostMinGap  = initDuration(milliseconds = 500)
  MaxFetchWorkers = 4

var workerChannel: Channel[FeedResult]
workerChannel.open()

proc hostOf(url: string): string =
  try: parseUri(url).hostname.toLowerAscii() except CatchableError: ""

proc fetchOne(hSession: HINTERNET, url: string, state: FeedState, args: FetchArgs): FeedResult =
  ## One feed's fetch/parse and its FeedState transition. Never raises.
  var newState = state
  newState.lastCheckedAt = args.now
  try:
    if hSession == nil:
      raise newException(WinHttpError, "WinHttpOpen failed")
    let (etag, lastMod) = buildConditionalHeaders(state)
    let resp = httpGet(hSession, url, args.policy.timeoutSec * 1000, etag, lastMod)
    newState.lastStatus = resp.statusCode

    case resp.statusCode
    of 304:
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount = 0
      newState.consecutiveNoChangeCount.inc
      newState.nextEligibleCheck = computeNextCheck(newState, args.policy.baseIntervalSec, args.now)
      result = FeedResult(url: url, ok: true, notModified: true, items: @[], newState: newState)
      # -- abort immediately, skip parsing entirely, per spec

    of 200:
      newState.etag = resp.headers.getOrDefault("etag", "")
      newState.lastModified = resp.headers.getOrDefault("last-modified", "")
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount = 0
      let prefixLen = min(1024, resp.body.len)
      let cs = detectCharset(resp.headers.getOrDefault("content-type", ""), resp.body[0 ..< prefixLen])
      let utf8Body = transcodeToUtf8(resp.body, cs)
      let parsed = parseFeedBody(utf8Body, args.policy.maxItemsPerFeed, args.policy.maxAgeSeconds)
      if parsed.ok:
        let items = stampFeedUrl(parsed.items, url)
        newState.lastSuccessAt = args.now
        newState.consecutiveNoChangeCount = if feedHasNewItems(items, args.seenKeys): 0
                                             else: newState.consecutiveNoChangeCount + 1
        newState.nextEligibleCheck = computeNextCheck(newState, args.policy.baseIntervalSec, args.now)
        result = FeedResult(url: url, ok: true, items: items, newState: newState)
      else:
        newState.consecutiveErrorCount.inc
        newState.nextEligibleCheck = args.now + initDuration(
          seconds = computeErrorBackoffSec(newState, args.policy.baseIntervalSec))
        result = FeedResult(url: url, ok: false, error: parsed.error, newState: newState)

    of 404, 410:
      newState.consecutive404Count.inc
      if newState.consecutive404Count >= args.policy.notFoundThreshold:
        newState.disabled = true
      newState.nextEligibleCheck = args.now + initDuration(seconds = args.policy.baseIntervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

    of 429, 500..599:
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount.inc
      let retryAfterSec = parseRetryAfter(resp.headers.getOrDefault("retry-after", ""), args.now)
      let delaySec = if retryAfterSec > 0:
                       clamp(retryAfterSec, args.policy.baseIntervalSec, MaxErrorBackoffSec)
                     else:
                       computeErrorBackoffSec(newState, args.policy.baseIntervalSec)
      newState.nextEligibleCheck = args.now + initDuration(seconds = delaySec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

    else: # other status (3xx is already followed by WinHTTP itself)
      newState.consecutiveErrorCount.inc
      newState.nextEligibleCheck = args.now + initDuration(seconds = args.policy.baseIntervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

  except CatchableError as e:
    newState.consecutiveErrorCount.inc
    newState.nextEligibleCheck = args.now + initDuration(
      seconds = computeErrorBackoffSec(newState, args.policy.baseIntervalSec))
    result = FeedResult(url: url, ok: false, error: e.msg.splitLines()[0], newState: newState)

proc fetchWorker(args: FetchArgs) {.thread.} =
  ## Fetches args.urls (all already due) in order on one WinHTTP session,
  ## keeping the same-host politeness gap. Sends exactly one result per URL.
  var hSession: HINTERNET = nil
  try:
    hSession = openSession(args.policy.userAgent)
  except CatchableError:
    discard # fetchOne reports it per feed
  defer:
    if hSession != nil: closeSession(hSession)
  var lastHostFetch = initTable[string, MonoTime]()
  for url in args.urls:
    let host = hostOf(url)
    if host.len > 0 and lastHostFetch.hasKey(host):
      let elapsed = getMonoTime() - lastHostFetch[host]
      if elapsed < SameHostMinGap:
        sleep(int((SameHostMinGap - elapsed).inMilliseconds))
    let state = args.states.getOrDefault(url, defaultFeedState())
    workerChannel.send(fetchOne(hSession, url, state, args))
    if host.len > 0:
      lastHostFetch[host] = getMonoTime()

proc fetchThreadProc(args: FetchArgs) {.thread.} =
  # Group due feeds by host: one host's feeds stay together on one worker.
  var groups = initOrderedTable[string, seq[string]]()
  var dueCount = 0
  for url in args.urls:
    let state = args.states.getOrDefault(url, defaultFeedState())
    if not isDue(state, args.now, args.policy.bypassSchedule, args.policy.bypassDisabled):
      continue # absent from results entirely -- mergeFetchResults (main
               # thread) fills the gap from its own cache
    let host = hostOf(url)
    groups.mgetOrPut(if host.len > 0: host else: url, @[]).add(url)
    inc dueCount

  let workerCount = min(MaxFetchWorkers, groups.len)
  var workerArgs = newSeq[FetchArgs](workerCount)
  for i in 0 ..< workerCount:
    workerArgs[i] = args
    workerArgs[i].urls = @[]
  var gi = 0
  for _, urls in groups:
    workerArgs[gi mod workerCount].urls.add(urls)
    inc gi

  var workers: array[MaxFetchWorkers, Thread[FetchArgs]]
  for i in 0 ..< workerCount:
    createThread(workers[i], fetchWorker, workerArgs[i])
  var results = newSeqOfCap[FeedResult](dueCount)
  for _ in 0 ..< dueCount:
    results.add(workerChannel.recv())
  for i in 0 ..< workerCount:
    joinThread(workers[i])

  resultChannel.send(results)
  if args.notifyHwnd != 0:
    discard PostMessageW(args.notifyHwnd, args.notifyMsg, 0, 0)

var fetchThread: Thread[FetchArgs]
var fetchStarted, fetchInFlight: bool

proc fetchAllAsync*(urls: seq[string], states: Table[string, FeedState],
                     seenKeys: HashSet[string], policy: FetchPolicy,
                     notifyHwnd: HWND = HWND(0), notifyMsg: UINT = 0): bool =
  ## Kicks off a background fetch of `urls` (a feed is actually attempted
  ## only if isDue() per its FeedState and `policy`). When it finishes,
  ## `notifyMsg` is posted to `notifyHwnd`; collect the outcome with
  ## pollResults() then. Returns false, starting nothing, while the previous
  ## fetch's results haven't been collected yet -- queue and retry after.
  if fetchInFlight:
    return false
  if fetchStarted:
    joinThread(fetchThread) # it already sent its results, so this returns promptly
  fetchInFlight = true
  fetchStarted  = true
  createThread(fetchThread, fetchThreadProc, FetchArgs(
    urls:       urls,
    states:     states,
    seenKeys:   seenKeys,
    policy:     policy,
    now:        getTime(),
    notifyHwnd: notifyHwnd,
    notifyMsg:  notifyMsg,
  ))
  true

proc pollResults*(): tuple[ready: bool, results: seq[FeedResult]] =
  ## Non-blocking: returns (true, results) if a fetch completed since the
  ## last call, (false, @[]) otherwise.
  let r = resultChannel.tryRecv()
  if r.dataAvailable:
    fetchInFlight = false
    (true, r.msg)
  else:
    (false, @[])
