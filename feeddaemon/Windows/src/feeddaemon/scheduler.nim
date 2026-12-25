## The one thread that works. Two phases per round:
##   fetch    every subscribed feed that is due is fetched (once per URL, whoever subscribed) and stored
##            in the daemon's own store. Needs no user identity, so it runs for feeds of apps that are
##            not running, or whose user is logged off.
##   deliver  for each app that has an identity token, new articles from the store are copied into its
##            own database, impersonating that user.
## feedcore's fetcher keeps its state in process globals (one fetch in flight at a time), which is why
## everything runs here. Idle cost is zero: with nothing due the thread sleeps in
## WaitForMultipleObjects(INFINITE), otherwise exactly until the next feed or delivery is due.
import std/[tables, os, json, strutils, sequtils, times]
import winim/lean
import feedcore/[fetcher, types, statestore]
import ./[common, registry, feedstore, sinks]

const
  UserAgentBase = ServiceName & "/" & DaemonVersion
  FallbackIntervalSec = 900 # only for a feed without its own interval; every subscribed feed has one
  FetchTimeoutSec = 15
  DeliverBatch = 500
  # fetchAllAsync's own deadline is per request; this bounds the whole cycle and the shutdown wait
  CycleDeadlineMs = 30 * 60 * 1000
  StopGraceMs = 20_000
  ErrorBackoffMs = 30_000
  BusyRetryMs = 5_000
  PruneEveryMs = 60 * 60 * 1000   # retention is in days: the full prune once an hour is plenty
  ProgressEveryMs = 30_000        # a long cycle logs how far it got, so the log does not look dead for minutes
  MidCycleDeliverMs = 15_000      # a long cycle hands new articles to the apps this often, not only at its end
  MinRefreshGapSec = 60           # a refresh asks one feed at most this often

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  discard SetEvent(cast[HANDLE](ctx))

type BatchProc = proc (batch: seq[FeedResult]) {.closure.}

var lastPruneTick: uint64   # scheduler thread only
var pruned = false
var busyRetry = false       # scheduler thread only: set by fetchPhase when feedcore still had a fetch in flight

proc waitFetch(onBatch: BatchProc): bool =
  ## Blocks until feedcore has delivered every feed (true) or the deadline / a service stop hits (false).
  ## Results are handed to `onBatch` as they come in, so a slow host does not hold back the others.
  ## feedcore rings `wakeEvent` only at the very end, so the partial results are polled; `wakeEvent` is
  ## shared with register/unregister, whose wake-ups are simply ignored here.
  let handles = [stopEvent, wakeEvent]
  let startTick = uint64(GetTickCount64())
  var stopSeenTick = 0'u64
  while true:
    let batch = pollPartialResults()
    if batch.len > 0: onBatch(batch)
    let (ready, _) = pollResults()
    if ready:
      let rest = pollPartialResults() # sent before the final list, so nothing is left behind
      if rest.len > 0: onBatch(rest)
      return true
    let nowTick = uint64(GetTickCount64())
    if stopSeenTick == 0 and WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0: stopSeenTick = nowTick
    if stopSeenTick != 0 and nowTick - stopSeenTick > StopGraceMs: return false
    if nowTick - startTick > CycleDeadlineMs: return false
    # stopEvent stays signalled once set, so after that only wakeEvent may be waited on
    if stopSeenTick != 0: discard WaitForSingleObject(wakeEvent, 200)
    else: discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, 250)

# -- Fetch ------------------------------------------------------------------------------

proc userAgent*(): string =
  ## "FeedDaemon/<version>", plus "(+contact)" when config.json has a "contact" (a URL or e-mail address) so
  ## the operator of a feed host can reach whoever is behind the traffic.
  result = UserAgentBase
  try:
    let config = parseJson(readFile(dataDir() / "config.json"))
    let contact = config{"contact"}.getStr().strip()
    if contact.len > 0 and contact.len <= 200 and not contact.anyIt(it < ' '):
      result.add " (+" & contact & ")"
  except CatchableError: discard

type Cycle = ref object
  ## State of one fetch cycle that the per-batch callback updates. A ref object built in its own small
  ## proc, because a closure over locals of fetchPhase (with its early returns) crashed in Nim.
  states: Table[string, FeedState]
  stats: FetchStats
  handled: int
  total: int                      # feeds in this cycle
  ingestMs: int64
  lastProgressTick, lastDeliverTick: uint64

proc deliverDue(): bool

proc batchHandler(cycle: Cycle): BatchProc =
  result = proc (batch: seq[FeedResult]) =
    for feedResult in batch: cycle.states[feedResult.url] = feedResult.newState
    let ingestStartTick = uint64(GetTickCount64())
    let batchStats = storeIngest(batch)
    cycle.ingestMs += int64(uint64(GetTickCount64()) - ingestStartTick)
    cycle.handled += batch.len
    cycle.stats.merge batchStats
    for feedResult in batch: logLine(feedLogLine(feedResult, batchStats.freshByUrl.getOrDefault(feedResult.url, 0)))
    if batchStats.fresh > 0: scheduleDeliver()
    let nowTick = uint64(GetTickCount64())
    if nowTick - cycle.lastDeliverTick >= MidCycleDeliverMs:
      cycle.lastDeliverTick = nowTick
      discard deliverDue()
    if nowTick - cycle.lastProgressTick >= ProgressEveryMs and cycle.handled < cycle.total:
      cycle.lastProgressTick = nowTick
      logLine("fetching: " & $cycle.handled & " of " & $cycle.total & " feed(s), " & $cycle.stats.fresh & " new article(s) so far")

proc fetchPhase(): bool =
  ## true if something was fetched or ingested (the idle round can then skip the working-set trim).
  let (due, _) = storeDueFeeds()
  if due.len == 0: return false
  var urls: seq[string]
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: maxAgeSeconds(),
                           notFoundThreshold: 8, baseIntervalSec: FallbackIntervalSec, userAgent: userAgent(), maxWorkers: 16,
                           jitterPercent: 10, streamResults: true)
  let statePath = dataDir() / "feedstate.json"
  let startTick = uint64(GetTickCount64())
  let cycle = Cycle(states: loadFeedStates(statePath), total: due.len, lastProgressTick: startTick, lastDeliverTick: startTick)
  var forcedCount = 0
  for dueFeed in due:
    urls.add dueFeed.url
    policy.feedIntervalSec[dueFeed.url] = dueFeed.intervalSec
    if dueFeed.maxIntervalSec > 0: policy.feedMaxIntervalSec[dueFeed.url] = dueFeed.maxIntervalSec
    # a new subscription or an explicit refresh ignores that feed's backoff (and its disabled flag),
    # not the backoff of the other feeds in this cycle. It never overrides a server's 429/503 (Retry-After)
    # and asks a feed at most once per MinRefreshGapSec, however often clients refresh (as on Linux).
    if dueFeed.forced:
      var feedState = cycle.states.getOrDefault(dueFeed.url, defaultFeedState())
      let now = getTime()
      let retryAfterHold = if feedState.lastStatus in [429, 503]: feedState.nextEligibleCheck else: fromUnix(0)
      let earliestNextCheck = max(retryAfterHold, feedState.lastCheckedAt + initDuration(seconds = MinRefreshGapSec))
      if earliestNextCheck > now:
        feedState.nextEligibleCheck = max(feedState.nextEligibleCheck, earliestNextCheck)
      else:
        inc forcedCount
        feedState.nextEligibleCheck = fromUnix(0)
        feedState.disabled = false
      cycle.states[dueFeed.url] = feedState
  logLine("fetching " & $urls.len & " feed(s)" & (if forcedCount > 0: " (" & $forcedCount & " forced)" else: ""))
  let loadStartTick = uint64(GetTickCount64())
  let seen = storeKnownKeys()
  let loadMs = int64(uint64(GetTickCount64()) - loadStartTick)
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  discard pollPartialResults()
  if not fetchAllAsync(urls, cycle.states, seen, policy, notifyWake, cast[int](wakeEvent)):
    logLine("fetcher busy, retrying in " & $(BusyRetryMs div 1000) & " s")
    busyRetry = true   # not touched: the feeds stay due, the main loop waits BusyRetryMs instead of spinning
    return false
  let fetchStartTick = uint64(GetTickCount64())
  let complete = waitFetch(batchHandler(cycle))
  let fetchMs = int64(uint64(GetTickCount64()) - fetchStartTick) - cycle.ingestMs
  if not complete:
    logLine("fetch timed out or interrupted after " & $cycle.handled & " of " & $urls.len & " feed(s)")
  storeTouch(urls) # feeds feedcore skipped (backoff) or never got to are also "done" for this interval
  saveFeedStates(pruneFeedStates(cycle.states, storeActiveUrls()), statePath)
  let nowTick = uint64(GetTickCount64())
  if not pruned or nowTick - lastPruneTick > PruneEveryMs:
    storePrune(seenKeepSec())
    lastPruneTick = nowTick
    pruned = true
  let stats = cycle.stats
  var msg = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: msg.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  if complete and cycle.handled < urls.len: msg.add ", " & $(urls.len - cycle.handled) & " skipped (backoff)"
  logLine(msg & ", " & $stats.fresh & " new article(s); ms: load " & $loadMs & ", fetch " & $fetchMs &
          ", ingest " & $cycle.ingestMs)
  true

# -- Delivery ------------------------------------------------------------------------------

proc deliver(app: AppSnapshot): tuple[status: string, fresh: int, tokenDead, retry: bool] =
  ## Copies everything the app has not been given yet into its database. The store is read as the
  ## service, the app's files are written as the app's user. A pull app (no work_dir) only gets the push signal.
  if app.workDir.len == 0:
    let waiting = storePending(app.appId, 1).items.len > 0
    if waiting and app.notifyEvent != 0: discard SetEvent(app.notifyEvent)
    return ((if waiting: "new articles waiting for `articles`" else: "up to date"), 0, false, false)
  try:
    while true:
      let (items, maxId) = storePending(app.appId, DeliverBatch)
      if items.len == 0: break
      if not impersonate(app.token):
        return ("impersonation failed (client session gone?)", result.fresh, true, false)
      var sink: Sink
      var opened = false
      try:
        sink = openSink(app.appId, app.workDir)
        opened = true
        result.fresh += sink.ingestItems(items)
      finally:
        if opened: sink.close()
        revert()
      storeMarkDelivered(app.appId, maxId)
      if app.notifyEvent != 0: discard SetEvent(app.notifyEvent)   # push: the app need not wait for its next status poll
      if WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0:
        return ("interrupted by service stop", result.fresh, false, true)
    result.status = $result.fresh & " new"
  except CatchableError as failure:
    result.status = "error: " & failure.msg
    result.retry = true

proc deliverDue(): bool =
  ## Delivers to every app that is due; true if there was one. Also called between fetch batches.
  var snapshot: AppSnapshot
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0 and takeDeliver(snapshot):
    result = true
    let deliveryResult = deliver(snapshot)
    discard CloseHandle(snapshot.token)
    if snapshot.notifyEvent != 0: discard CloseHandle(snapshot.notifyEvent)
    if deliveryResult.tokenDead: expireToken(snapshot.appId)
    finishDeliver(snapshot.appId, deliveryResult.status, deliveryResult.fresh, deliveryResult.retry)
    logLine(snapshot.appId & ": " & deliveryResult.status)

# -- Main loop --------------------------------------------------------------------------------

proc schedulerBody() =
  let handles = [stopEvent, wakeEvent]
  try:
    storePrune(seenKeepSec()) # e.g. articles that outlived retention_days while the service was stopped
    lastPruneTick = uint64(GetTickCount64())
    pruned = true
  except CatchableError as failure: logLine("prune failed: " & failure.msg)
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0:
    var failed = false
    var worked = false
    busyRetry = false
    try: worked = fetchPhase()
    except CatchableError as failure:
      failed = true
      logLine("fetch phase failed: " & failure.msg)
    if deliverDue(): worked = true
    # Hand the TLS/parser pages back to the OS while idle (they fault back in on the next round);
    # a round that did nothing has nothing to hand back.
    if worked: discard SetProcessWorkingSetSize(GetCurrentProcess(), SIZE_T(-1), SIZE_T(-1))
    var waitMs = nextDeliverMs()
    try:
      let (dueFeeds, feedMs) = storeDueFeeds()
      let feedWait = if dueFeeds.len > 0: 0'i64 else: feedMs
      if feedWait >= 0 and (waitMs < 0 or feedWait < waitMs): waitMs = feedWait
    except CatchableError as failure:
      failed = true
      logLine("schedule failed: " & failure.msg)
    if busyRetry: waitMs = BusyRetryMs.int64   # the feeds are still due, which would otherwise make this a busy loop
    if failed: waitMs = max(waitMs, ErrorBackoffMs.int64)
    let timeout = if waitMs < 0: INFINITE else: DWORD(min(waitMs, 24'i64 * 3600 * 1000))
    discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, timeout)

proc schedulerMain(unused: int) {.thread.} =
  discard unused
  {.cast(gcsafe).}:
    schedulerBody()

var schedulerThread: Thread[int]

proc startScheduler*() = createThread(schedulerThread, schedulerMain, 0)
proc joinScheduler*() = joinThread(schedulerThread)
