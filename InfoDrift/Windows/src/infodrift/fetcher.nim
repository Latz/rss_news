## Fetches feeds in background threads, handing results back via a global
## channel plus a posted notify message (see fetchAllAsync). Each refresh
## cycle groups the due feeds by host and fans the groups out to up to
## MaxFetchWorkers threads: one slow or hanging host no longer holds up the
## others, while feeds on the same host stay sequential and rate-limited.
##
## Body parsing (feedbody.nim) and scheduling/backoff/merge logic
## (fetchschedule.nim) live in their own modules; this file is just the
## thread orchestration around them.

import std/[tables, sets, monotimes, uri, os, times, strutils, httpcore]
from winim/lean import HWND, UINT, PostMessageW
import ./model
import ./fetcher/[feedbody, fetchschedule, winhttp, charset]

export feedbody, fetchschedule, winhttp

type
  FetchPolicy* = object
    ## Settings for one fetch cycle, taken from Config.
    timeoutSec*, maxItemsPerFeed*, maxAgeSeconds*: int   # per-request timeout; per-feed item cap; drop items older than this (0 = keep)
    bypassSchedule*: bool  # ignore FeedState.nextEligibleCheck -- fetch every
                           # enabled feed now (startup, settings-saved, manual
                           # refresh)
    bypassDisabled*: bool  # also ignore FeedState.disabled -- the manual
                           # "Refresh" escape hatch, since there's no UI to
                           # otherwise clear a disabled feed
    notFoundThreshold*: int # consecutive 404/410 count that flips disabled=true
    baseIntervalSec*: int   # cfg.refreshIntervalMinutes*60 -- the "1x" anchor
                            # adaptive backoff multiplies/divides from, and the
                            # fallback for a feed absent from feedIntervalSec
    feedIntervalSec*: Table[string, int] # per-feed override of baseIntervalSec,
                            # keyed by feed URL (see config.effectiveRefreshMinutes)
    userAgent*: string
    proxy*: string         # "" = Windows default proxy, else "host:port"
    maxWorkers*: int       # parallel fetch threads (1..MaxFetchWorkers)

  FetchArgs = object
    ## Everything a fetch thread needs (copied into the thread).
    urls:     seq[string]                 # all feeds of this cycle; not-due ones are skipped
    states:   Table[string, FeedState]    # per-feed HTTP cache/backoff state, by URL
    seenKeys: HashSet[string]             # headline keys already seen (to detect new items)
    policy:   FetchPolicy
    now:      Time # captured once at kickoff (main thread) for deterministic
                   # scheduling math -- separate from the real-time
                   # getMonoTime() calls used for the domain-stagger sleep
    notifyHwnd: HWND # receives notifyMsg once results are in resultChannel
    notifyMsg:  UINT

var resultChannel*: Channel[seq[FeedResult]]   # fetch thread -> UI: one batch per cycle
resultChannel.open()

# -- Fetch thread ---------------------------------------------------------

const
  SameHostMinGap  = initDuration(milliseconds = 500)   # minimum pause between two requests to one host
  MaxFetchWorkers = 16                                 # upper limit for parallel worker threads

var workerChannel: Channel[FeedResult]   # workers -> fetch thread: one result per URL
workerChannel.open()

proc hostOf(url: string): string =
  ## Lower-case host name of a URL, "" if it can't be parsed.
  try: parseUri(url).hostname.toLowerAscii() except CatchableError: ""

proc fetchOne(hSession: HINTERNET, url: string, state: FeedState, args: FetchArgs): FeedResult =
  ## One feed's fetch/parse and its FeedState transition. Never raises.
  var newState = state
  newState.lastCheckedAt = args.now
  let intervalSec = args.policy.feedIntervalSec.getOrDefault(url, args.policy.baseIntervalSec)
  try:
    if hSession == nil:
      raise newException(WinHttpError, "WinHttpOpen failed")
    let (etag, lastMod) = buildConditionalHeaders(state)
    let resp = httpGet(hSession, url, args.policy.timeoutSec * 1000, etag, lastMod)
    newState.lastStatus = resp.statusCode

    # each status class updates the counters and schedules the next check differently
    case resp.statusCode
    of 304:   # unchanged: reuse cached items, back off a little
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount = 0
      newState.consecutiveNoChangeCount.inc
      newState.nextEligibleCheck = computeNextCheck(newState, intervalSec, args.now)
      result = FeedResult(url: url, ok: true, notModified: true, items: @[], newState: newState)
      # -- abort immediately, skip parsing entirely, per spec

    of 200:   # new content: remember the cache headers, transcode to UTF-8, parse
      newState.etag = resp.headers.getOrDefault("etag", "")
      newState.lastModified = resp.headers.getOrDefault("last-modified", "")
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount = 0
      let prefixLen = min(1024, resp.body.len)
      let charset = detectCharset(resp.headers.getOrDefault("content-type", ""), resp.body[0 ..< prefixLen])
      let utf8Body = transcodeToUtf8(resp.body, charset)
      let parsed = parseFeedBody(utf8Body, args.policy.maxItemsPerFeed, args.policy.maxAgeSeconds)
      if parsed.ok:   # usable feed: no-change counter grows only if nothing new appeared
        let items = stampFeedUrl(parsed.items, url)
        newState.lastSuccessAt = args.now
        newState.consecutiveNoChangeCount = if feedHasNewItems(items, args.seenKeys): 0
                                             else: newState.consecutiveNoChangeCount + 1
        newState.nextEligibleCheck = computeNextCheck(newState, intervalSec, args.now)
        result = FeedResult(url: url, ok: true, items: items, newState: newState)
      else:   # 200 but not a valid feed: counts as an error
        newState.consecutiveErrorCount.inc
        newState.nextEligibleCheck = args.now + initDuration(
          seconds = computeErrorBackoffSec(newState, intervalSec))
        result = FeedResult(url: url, ok: false, error: parsed.error, newState: newState)

    of 404, 410:   # gone: after enough in a row the feed is disabled (see notFoundThreshold)
      newState.consecutive404Count.inc
      if newState.consecutive404Count >= args.policy.notFoundThreshold:
        newState.disabled = true
      newState.nextEligibleCheck = args.now + initDuration(seconds = intervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

    of 429, 500..599:   # rate-limited or server error: honour Retry-After, else exponential backoff
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount.inc
      let retryAfterSec = parseRetryAfter(resp.headers.getOrDefault("retry-after", ""), args.now)
      let delaySec = if retryAfterSec > 0:
                       clamp(retryAfterSec, intervalSec, MaxErrorBackoffSec)
                     else:
                       computeErrorBackoffSec(newState, intervalSec)
      newState.nextEligibleCheck = args.now + initDuration(seconds = delaySec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

    else: # other status (3xx is already followed by WinHTTP itself)
      newState.consecutiveErrorCount.inc
      newState.nextEligibleCheck = args.now + initDuration(seconds = intervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $resp.statusCode, newState: newState)

  except CatchableError as err:   # transport failure (DNS, connect, TLS, timeout)
    newState.consecutiveErrorCount.inc
    newState.nextEligibleCheck = args.now + initDuration(
      seconds = computeErrorBackoffSec(newState, intervalSec))
    result = FeedResult(url: url, ok: false, error: err.msg.splitLines()[0], newState: newState)

proc fetchWorker(args: FetchArgs) {.thread.} =
  ## Fetches args.urls (all already due) in order on one WinHTTP session,
  ## keeping the same-host politeness gap. Sends exactly one result per URL.
  var hSession: HINTERNET = nil
  try:
    hSession = openSession(args.policy.userAgent, args.policy.proxy)
  except CatchableError:
    discard # fetchOne reports it per feed
  defer:
    if hSession != nil: closeSession(hSession)
  var lastHostFetch = initTable[string, MonoTime]()   # host -> time of its last request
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
  ## Coordinator thread of one cycle: distributes the due feeds over worker threads,
  ## collects one result per feed, sends the batch and notifies the UI.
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

  # spread the host groups round-robin over the workers
  let workerCount = min(clamp(args.policy.maxWorkers, 1, MaxFetchWorkers), groups.len)
  var workerArgs = newSeq[FetchArgs](workerCount)
  for i in 0 ..< workerCount:
    workerArgs[i] = args
    workerArgs[i].urls = @[]
  var groupIdx = 0
  for _, urls in groups:
    workerArgs[groupIdx mod workerCount].urls.add(urls)
    inc groupIdx

  # start the workers, then wait for exactly one result per due feed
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

var fetchThread: Thread[FetchArgs]   # the coordinator thread
var fetchStarted, fetchInFlight: bool   # ever started / results not yet collected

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
  let recvResult = resultChannel.tryRecv()
  if recvResult.dataAvailable:
    fetchInFlight = false
    (true, recvResult.msg)
  else:
    (false, @[])

proc checkFeed*(url: string, timeoutSec: int, userAgent, proxy: string): tuple[status, title: string] =
  ## One-off reachability/validity test for the feed manager: status "OK", an
  ## HTTP status such as "404 Not Found", "Not a valid feed", or the error
  ## text, plus the feed's channel title when it has items.
  ## Never raises; safe to call from a worker thread.
  var hSession: HINTERNET = nil
  try:
    hSession = openSession(userAgent, proxy)
    let resp = httpGet(hSession, url, timeoutSec * 1000)
    if resp.statusCode == 200:
      let prefixLen = min(1024, resp.body.len)
      let charset = detectCharset(resp.headers.getOrDefault("content-type", ""), resp.body[0 ..< prefixLen])
      let parsed = parseFeedBody(transcodeToUtf8(resp.body, charset), 10, 0)
      result.status = if parsed.ok: "OK" else: "Not a valid feed"
      if parsed.ok and parsed.items.len > 0: result.title = parsed.items[0].feedTitle
    else:
      result.status = $HttpCode(resp.statusCode)
  except WinHttpError:
    result.status = "Connection failed"
  except CatchableError as err:
    result.status = err.msg.splitLines()[0]
  finally:
    if hSession != nil: closeSession(hSession)
