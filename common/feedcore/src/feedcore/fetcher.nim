## Fetches feeds in background threads, handing results back via a global
## channel plus a posted notify message (see fetchAllAsync). Each refresh
## cycle groups the due feeds by host and fans the groups out to up to
## MaxFetchWorkers threads: one slow or hanging host no longer holds up the
## others, while feeds on the same host stay sequential and rate-limited.
##
## Body parsing (feedbody.nim) and scheduling/backoff/merge logic
## (fetchschedule.nim) live in their own modules; this file is just the
## thread orchestration around them.

import std/[tables, sets, monotimes, uri, os, times, strutils, httpcore, hashes, locks]
import ./types, ./http, ./feedbody, ./fetchschedule, ./charset

export types, feedbody, fetchschedule, http

type
  NotifyProc* = proc (context: int) {.nimcall, gcsafe.}
    ## Called on the fetch thread once results are waiting in the channel.
    ## Must only wake the UI thread (e.g. PostMessageW to a window handle
    ## passed as `context`); collect the outcome with pollResults() there.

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
                            # adaptive backoff multiplies/divides from, and the
                            # fallback for a feed absent from feedIntervalSec
    feedIntervalSec*: Table[string, int] # per-feed override of baseIntervalSec,
                            # keyed by feed URL (see config.effectiveRefreshMinutes)
    maxIntervalSec*: int    # longest gap quiet-feed backoff may reach (0 = DefaultMaxIntervalSec, 1 day)
    feedMaxIntervalSec*: Table[string, int] # per-feed override of maxIntervalSec, keyed by feed URL
    userAgent*: string
    proxy*: string         # "" = system default (Windows) / none, else "host:port"
    maxWorkers*: int       # parallel fetch threads (1..MaxFetchWorkers)
    jitterPercent*: int    # +-% randomly added to the next-check delay after a successful poll or 304
                           # (0 = exact), so feeds due together do not stay in lock-step
    streamResults*: bool   # also hand each result over as soon as it is in (pollPartialResults), not only
                           # with the whole cycle's pollResults; the caller must then drain the partial ones

  FetchArgs = object
    urls:     seq[string]
    states:   Table[string, FeedState]
    seenKeys: HashSet[string]     # the coordinator thread's copy (the workers get seenShared instead)
    seenShared: ptr HashSet[string] # read-only view of it for the workers, which the coordinator outlives
    policy:   FetchPolicy
    now:      Time # captured once at kickoff (main thread) for deterministic
                   # scheduling math -- separate from the real-time
                   # getMonoTime() calls used for the domain-stagger sleep
    notify:        NotifyProc # called once results are in resultChannel, may be nil
    notifyContext: int

var resultChannel*: Channel[seq[FeedResult]]
resultChannel.open()

var partialChannel: Channel[FeedResult]
partialChannel.open()

# -- Fetch thread ---------------------------------------------------------

const
  SameHostMinGap  = initDuration(milliseconds = 500)
  MaxFetchWorkers = 16

var workerChannel: Channel[FeedResult]
workerChannel.open()

proc hostOf(url: string): string =
  try: parseUri(url).hostname.toLowerAscii() except CatchableError: ""

# When a host was last asked, for the whole process: a new fetch cycle (and its fresh worker threads)
# must keep the gap to the previous one too, e.g. feeds added one by one.
var hostGapLock: Lock
var lastHostFetch {.guard: hostGapLock.} = initTable[string, MonoTime]()
initLock(hostGapLock)

template withHostGaps(body: untyped) =
  # nimqc:ignore(sink/cast) reason="a global table, only touched under its lock"
  {.cast(gcsafe).}:
    withLock hostGapLock: body

proc waitHostGap(host: string) =
  if host.len == 0: return
  var waitMs = 0'i64
  withHostGaps:
    if lastHostFetch.hasKey(host):
      let elapsed = getMonoTime() - lastHostFetch[host]
      if elapsed < SameHostMinGap: waitMs = (SameHostMinGap - elapsed).inMilliseconds
  if waitMs > 0: sleep(int(waitMs))

proc noteHostFetch(host: string) =
  if host.len == 0: return
  withHostGaps:
    lastHostFetch[host] = getMonoTime()

proc markUnchanged(newState: var FeedState, previous: FeedState, headerIntervalHintSec, intervalSec, maxIntervalSec: int,
                   args: FetchArgs, jitterSeed: int64) =
  ## A poll that brought nothing new (304, or a 200 with the body of last time): quiet-feed counters and the next check.
  newState.consecutive404Count = 0
  newState.consecutiveErrorCount = 0
  # a 304 has no body to carry <ttl>: the last 200's hint stays unless the headers say more
  newState.serverHintSec = max(headerIntervalHintSec, previous.serverHintSec)
  let baseSec = max(intervalSec, newState.serverHintSec)
  newState.consecutiveNoChangeCount = nextNoChangeCount(newState.consecutiveNoChangeCount, baseSec, maxIntervalSec, false)
  newState.nextEligibleCheck = withJitter(
    computeNextCheck(newState, baseSec, args.now, maxIntervalSec),
    args.now, args.policy.jitterPercent, jitterSeed)

proc utf8BodyOf(response: HttpResponse): string =
  let prefixLen = min(1024, response.body.len)
  let charset = detectCharset(response.headers.getOrDefault("content-type", ""), response.body[0 ..< prefixLen])
  transcodeToUtf8(response.body, charset)

proc noteNotFound(newState: var FeedState, askedRedirectTarget: bool, notFoundThreshold: int) =
  ## A 404 or 410.
  if askedRedirectTarget:
    # the remembered redirect target is gone: start over from the subscribed URL next time
    newState.redirectUrl = ""
    newState.etag = ""
    newState.lastModified = ""
  else:
    newState.consecutive404Count.inc
  if newState.consecutive404Count >= notFoundThreshold:
    newState.disabled = true

proc serverErrorDelaySec(response: HttpResponse, newState: FeedState, intervalSec: int, now: Time): int =
  ## Seconds to the next try after a 401, 403, 429 or 5xx: the server's Retry-After within bounds, else the error backoff.
  let retryAfterSec = parseRetryAfter(response.headers.getOrDefault("retry-after", ""), now)
  if retryAfterSec > 0: clamp(retryAfterSec, min(intervalSec, MaxErrorBackoffSec), MaxErrorBackoffSec)
  else: computeErrorBackoffSec(newState, intervalSec)

proc fetchOne(httpSession: HttpSession, url: string, state: FeedState, args: FetchArgs): FeedResult =
  ## One feed's fetch/parse and its FeedState transition. Never raises.
  var newState = state
  newState.lastCheckedAt = args.now
  let jitterSeed = int64(hash(url)) xor args.now.toUnix()
  let intervalSec = args.policy.feedIntervalSec.getOrDefault(url, args.policy.baseIntervalSec)
  let maxIntervalSec = args.policy.feedMaxIntervalSec.getOrDefault(url, args.policy.maxIntervalSec)
  try:
    if httpSession == nil:
      raise newException(TransportError, "HTTP session could not be opened")
    let (etag, lastModified) = buildConditionalHeaders(state, args.now)
    # a permanent redirect seen earlier is asked for directly: one request instead of two per poll
    let requestUrl = if state.redirectUrl.len > 0: state.redirectUrl else: url
    let response = httpGet(httpSession, requestUrl, args.policy.timeoutSec * 1000, etag, lastModified)
    if response.permanentUrl.len > 0: newState.redirectUrl = response.permanentUrl
    newState.lastStatus = response.statusCode
    let headerIntervalHintSec = serverIntervalHint(response.headers, 0, args.now)

    case response.statusCode
    of 304:
      markUnchanged(newState, state, headerIntervalHintSec, intervalSec, maxIntervalSec, args, jitterSeed)
      result = FeedResult(url: url, ok: true, notModified: true, items: @[], newState: newState)
      # -- abort immediately, skip parsing entirely, per spec

    of 200:
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount = 0
      let newBodyHash = bodyHashOf(response.body, args.policy.maxItemsPerFeed)
      if state.bodyHash == newBodyHash:
        # the same bytes that parsed last time (servers without ETag/Last-Modified answer every poll with
        # a full 200): nothing to parse, the answer is the same as for a 304
        newState.etag = response.headers.getOrDefault("etag", "")
        newState.lastModified = response.headers.getOrDefault("last-modified", "")
        newState.lastSuccessAt = args.now
        markUnchanged(newState, state, headerIntervalHintSec, intervalSec, maxIntervalSec, args, jitterSeed)
        return FeedResult(url: url, ok: true, notModified: true, items: @[], newState: newState)
      let utf8Body = utf8BodyOf(response)
      let parsedFeed = parseFeedBody(utf8Body, args.policy.maxItemsPerFeed, args.policy.maxAgeSeconds)
      if parsedFeed.ok:
        newState.bodyHash = newBodyHash
        # Validators only for a body that parsed: remembering the ETag of a
        # broken body would turn the next request into a 304 and hide the error.
        newState.etag = response.headers.getOrDefault("etag", "")
        newState.lastModified = response.headers.getOrDefault("last-modified", "")
        let items = stampFeedUrl(parsedFeed.items, url)
        newState.lastSuccessAt = args.now
        newState.serverHintSec = serverIntervalHint(response.headers, feedTtlMinutes(utf8Body), args.now)
        let baseSec = max(intervalSec, newState.serverHintSec)
        newState.consecutiveNoChangeCount = nextNoChangeCount(newState.consecutiveNoChangeCount, baseSec, maxIntervalSec,
                                                              feedHasNewItems(items, args.seenShared[]))
        newState.nextEligibleCheck = withJitter(
          computeNextCheck(newState, baseSec, args.now, maxIntervalSec),
          args.now, args.policy.jitterPercent, jitterSeed)
        result = FeedResult(url: url, ok: true, items: items, newState: newState)
      else:
        newState.consecutiveErrorCount.inc
        newState.nextEligibleCheck = args.now + initDuration(
          seconds = computeErrorBackoffSec(newState, intervalSec))
        result = FeedResult(url: url, ok: false, error: parsedFeed.error, newState: newState)

    of 404, 410:
      noteNotFound(newState, state.redirectUrl.len > 0, args.policy.notFoundThreshold)
      newState.nextEligibleCheck = args.now + initDuration(seconds = intervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $response.statusCode, newState: newState)

    of 401, 403, 429, 500..599: # 401/403 (blocked/paywalled) back off like server errors, not at the base rate
      newState.consecutive404Count = 0
      newState.consecutiveErrorCount.inc
      let delaySec = serverErrorDelaySec(response, newState, intervalSec, args.now)
      newState.nextEligibleCheck = args.now + initDuration(seconds = delaySec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $response.statusCode, newState: newState)

    else: # other status (3xx is already followed by WinHTTP itself)
      newState.consecutiveErrorCount.inc
      newState.nextEligibleCheck = args.now + initDuration(seconds = intervalSec)
      result = FeedResult(url: url, ok: false, error: "HTTP " & $response.statusCode, newState: newState)

  except CatchableError as err:
    newState.consecutiveErrorCount.inc
    newState.nextEligibleCheck = args.now + initDuration(
      seconds = computeErrorBackoffSec(newState, intervalSec, firstRetryAtBase = err of TransportError))
    result = FeedResult(url: url, ok: false, error: err.msg.splitLines()[0], newState: newState)

proc fetchWorker(args: FetchArgs) {.thread.} =
  ## Fetches args.urls (all already due) in order on one WinHTTP session,
  ## keeping the same-host politeness gap. Sends exactly one result per URL.
  var httpSession: HttpSession = nil
  try:
    httpSession = openSession(args.policy.userAgent, args.policy.proxy)
  except CatchableError:
    discard # fetchOne reports it per feed
  defer:
    if httpSession != nil: closeSession(httpSession)
  for url in args.urls:
    let host = hostOf(url)
    waitHostGap(host)
    let state = args.states.getOrDefault(url, defaultFeedState())
    workerChannel.send(fetchOne(httpSession, url, state, args))
    noteHostFetch(host)

proc dueUrlsByHost(args: FetchArgs, dueCount: var int): OrderedTable[string, seq[string]] =
  ## The due feeds grouped by host: one host's feeds stay together on one worker.
  for url in args.urls:
    let state = args.states.getOrDefault(url, defaultFeedState())
    if not isDue(state, args.now, args.policy.bypassSchedule, args.policy.bypassDisabled):
      continue # absent from results entirely -- mergeFetchResults (main
               # thread) fills the gap from its own cache
    let host = hostOf(url)
    result.mgetOrPut(if host.len > 0: host else: url, @[]).add(url)
    inc dueCount

proc fetchThreadProc(args: FetchArgs) {.thread.} =
  var dueCount = 0
  let feedUrlsByHost = dueUrlsByHost(args, dueCount)

  let workerCount = min(clamp(args.policy.maxWorkers, 1, MaxFetchWorkers), feedUrlsByHost.len)
  var workerArgs = newSeq[FetchArgs](workerCount)
  for workerIndex in 0 ..< workerCount:
    # a worker needs only its own feeds' states; the (large) seen set is shared, not copied
    workerArgs[workerIndex] = FetchArgs(seenShared: unsafeAddr args.seenKeys, policy: args.policy, now: args.now)
  var hostGroupIndex = 0
  for _, hostUrls in feedUrlsByHost:
    let targetWorker = hostGroupIndex mod workerCount
    workerArgs[targetWorker].urls.add(hostUrls)
    for feedUrl in hostUrls: workerArgs[targetWorker].states[feedUrl] = args.states.getOrDefault(feedUrl, defaultFeedState())
    inc hostGroupIndex

  var workers: array[MaxFetchWorkers, Thread[FetchArgs]]
  for workerIndex in 0 ..< workerCount:
    createThread(workers[workerIndex], fetchWorker, workerArgs[workerIndex])
  var results = newSeqOfCap[FeedResult](dueCount)
  for _ in 0 ..< dueCount:
    let feedResult = workerChannel.recv()
    results.add(feedResult)
    if args.policy.streamResults: partialChannel.send(feedResult)
  for workerIndex in 0 ..< workerCount:
    joinThread(workers[workerIndex])

  resultChannel.send(results)
  if args.notify != nil:
    args.notify(args.notifyContext)

var fetchThread: Thread[FetchArgs]
var fetchStarted, fetchInFlight: bool

proc fetchAllAsync*(urls: seq[string], states: Table[string, FeedState],
                     seenKeys: HashSet[string], policy: FetchPolicy,
                     notify: NotifyProc = nil, notifyContext: int = 0): bool =
  ## Kicks off a background fetch of `urls` (a feed is actually attempted
  ## only if isDue() per its FeedState and `policy`). When it finishes,
  ## `notify(notifyContext)` is called (from the fetch thread); collect the
  ## outcome with pollResults() then, or just poll on a timer. Returns false, starting nothing, while the previous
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
    notify:        notify,
    notifyContext: notifyContext,
  ))
  true

proc pollPartialResults*(): seq[FeedResult] =
  ## Non-blocking: the results that came in since the last call, one per feed, while a fetch started with
  ## policy.streamResults is still running (they are also part of the final pollResults list).
  while true:
    let received = partialChannel.tryRecv()
    if not received.dataAvailable: break
    result.add received.msg

proc pollResults*(): tuple[ready: bool, results: seq[FeedResult]] =
  ## Non-blocking: returns (true, results) if a fetch completed since the
  ## last call, (false, @[]) otherwise.
  let recvResult = resultChannel.tryRecv()
  if recvResult.dataAvailable:
    fetchInFlight = false
    (true, recvResult.msg)
  else:
    (false, @[])

type FeedCheckHook* = proc (url: string): tuple[handled: bool, status, title: string] {.nimcall, gcsafe.}

var customFeedCheck*: FeedCheckHook
  ## Optional: a program whose feed list holds addresses that are not RSS/Atom (an API that answers JSON) answers the
  ## check for those itself (`handled`); every other address takes the normal way. nil = no hook.

proc checkResponse(response: HttpResponse): tuple[status, title: string] =
  if response.statusCode != 200:
    result.status = if response.statusCode in 100 .. 599: $HttpCode(response.statusCode)
                    else: "HTTP " & $response.statusCode
    return
  let parsedFeed = parseFeedBody(utf8BodyOf(response), 10, 0)
  result.status = if parsedFeed.ok: "OK" else: "Not a valid feed"
  if parsedFeed.ok and parsedFeed.items.len > 0: result.title = parsedFeed.items[0].feedTitle

proc checkFeed*(url: string, timeoutSec: int, userAgent, proxy: string): tuple[status, title: string] =
  ## One-off reachability/validity test for the feed manager: status "OK", an
  ## HTTP status such as "404 Not Found", "Not a valid feed", or the error
  ## text, plus the feed's channel title when it has items.
  ## Never raises; safe to call from a worker thread.
  if customFeedCheck != nil:
    let customCheck = customFeedCheck(url)
    if customCheck.handled: return (customCheck.status, customCheck.title)
  var httpSession: HttpSession = nil
  try:
    httpSession = openSession(userAgent, proxy)
    let response = httpGet(httpSession, url, timeoutSec * 1000)
    result = checkResponse(response)
  except TransportError:
    result.status = "Connection failed"
  except CatchableError as err:
    result.status = err.msg.splitLines()[0]
  finally:
    if httpSession != nil: closeSession(httpSession)
