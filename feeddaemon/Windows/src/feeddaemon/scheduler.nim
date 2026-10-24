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
  UserAgentBase = "FeedDaemon/0.1"
  FallbackIntervalSec = 900 # only for a feed without its own interval; every subscribed feed has one
  FetchTimeoutSec = 15
  DeliverBatch = 2000
  # fetchAllAsync's own deadline is per request; this bounds the whole cycle and the shutdown wait
  CycleDeadlineMs = 10 * 60 * 1000
  StopGraceMs = 20_000
  ErrorBackoffMs = 30_000
  BusyRetryMs = 5_000
  PruneEveryMs = 60 * 60 * 1000   # retention is in days: the full prune once an hour is plenty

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
  let started = uint64(GetTickCount64())
  var stopSeen = 0'u64
  while true:
    let batch = pollPartialResults()
    if batch.len > 0: onBatch(batch)
    let (ready, _) = pollResults()
    if ready:
      let rest = pollPartialResults() # sent before the final list, so nothing is left behind
      if rest.len > 0: onBatch(rest)
      return true
    let now = uint64(GetTickCount64())
    if stopSeen == 0 and WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0: stopSeen = now
    if stopSeen != 0 and now - stopSeen > StopGraceMs: return false
    if now - started > CycleDeadlineMs: return false
    # stopEvent stays signalled once set, so after that only wakeEvent may be waited on
    if stopSeen != 0: discard WaitForSingleObject(wakeEvent, 200)
    else: discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, 250)

# -- Fetch ------------------------------------------------------------------------------

proc userAgent(): string =
  ## "FeedDaemon/0.1", plus "(+contact)" when config.json has a "contact" (a URL or e-mail address) so
  ## the operator of a feed host can reach whoever is behind the traffic.
  result = UserAgentBase
  try:
    let cfg = parseJson(readFile(dataDir() / "config.json"))
    let contact = cfg{"contact"}.getStr().strip()
    if contact.len > 0 and contact.len <= 200 and not contact.anyIt(it < ' '):
      result.add " (+" & contact & ")"
  except CatchableError: discard

type Cycle = ref object
  ## State of one fetch cycle that the per-batch callback updates. A ref object built in its own small
  ## proc, because a closure over locals of fetchPhase (with its early returns) crashed in Nim.
  states: Table[string, FeedState]
  stats: FetchStats
  handled: int
  ingestMs: int64

proc batchHandler(c: Cycle): BatchProc =
  result = proc (batch: seq[FeedResult]) =
    for r in batch: c.states[r.url] = r.newState
    let t0 = uint64(GetTickCount64())
    let part = storeIngest(batch)
    c.ingestMs += int64(uint64(GetTickCount64()) - t0)
    c.handled += batch.len
    c.stats.merge part
    if part.fresh > 0: scheduleDeliver()

proc fetchPhase(): bool =
  ## true if something was fetched or ingested (the idle round can then skip the working-set trim).
  let (due, _) = storeDueFeeds()
  if due.len == 0: return false
  var urls: seq[string]
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: maxAgeSeconds(),
                           notFoundThreshold: 8, baseIntervalSec: FallbackIntervalSec, userAgent: userAgent(), maxWorkers: 6,
                           jitterPercent: 10, streamResults: true)
  let statePath = dataDir() / "feedstate.json"
  let cycle = Cycle(states: loadFeedStates(statePath))
  for d in due:
    urls.add d.url
    policy.feedIntervalSec[d.url] = d.intervalSec
    # a new subscription or an explicit refresh ignores that feed's backoff (and its disabled flag),
    # not the backoff of the other feeds in this cycle
    if d.forced:
      var st = cycle.states.getOrDefault(d.url, defaultFeedState())
      st.nextEligibleCheck = fromUnix(0)
      st.disabled = false
      cycle.states[d.url] = st
  let t0 = uint64(GetTickCount64())
  let seen = storeKnownUrls()
  let loadMs = int64(uint64(GetTickCount64()) - t0)
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  discard pollPartialResults()
  if not fetchAllAsync(urls, cycle.states, seen, policy, notifyWake, cast[int](wakeEvent)):
    logLine("fetcher busy, retrying in " & $(BusyRetryMs div 1000) & " s")
    busyRetry = true   # not touched: the feeds stay due, the main loop waits BusyRetryMs instead of spinning
    return false
  let tFetch = uint64(GetTickCount64())
  let complete = waitFetch(batchHandler(cycle))
  let fetchMs = int64(uint64(GetTickCount64()) - tFetch) - cycle.ingestMs
  if not complete:
    logLine("fetch timed out or interrupted after " & $cycle.handled & " of " & $urls.len & " feed(s)")
  storeTouch(urls) # feeds feedcore skipped (backoff) or never got to are also "done" for this interval
  saveFeedStates(pruneFeedStates(cycle.states, storeActiveUrls()), statePath)
  let tick = uint64(GetTickCount64())
  if not pruned or tick - lastPruneTick > PruneEveryMs:
    storePrune()
    lastPruneTick = tick
    pruned = true
  let stats = cycle.stats
  var msg = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: msg.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  logLine(msg & ", " & $stats.fresh & " new article(s); ms: load " & $loadMs & ", fetch " & $fetchMs &
          ", ingest " & $cycle.ingestMs)
  true

# -- Delivery ------------------------------------------------------------------------------

proc deliver(a: AppSnapshot): tuple[status: string, fresh: int, tokenDead, retry: bool] =
  ## Copies everything the app has not been given yet into its database. The store is read as the
  ## service, the app's files are written as the app's user.
  try:
    while true:
      let (items, maxId) = storePending(a.appId, DeliverBatch)
      if items.len == 0: break
      if not impersonate(a.token):
        return ("impersonation failed (client session gone?)", result.fresh, true, false)
      var sink: Sink
      var opened = false
      try:
        sink = openSink(a.appId, a.workDir)
        opened = true
        result.fresh += sink.ingestItems(items)
      finally:
        if opened: sink.close()
        revert()
      storeMarkDelivered(a.appId, maxId)
      if a.notifyEvent != 0: discard SetEvent(a.notifyEvent)   # push: the app need not wait for its next status poll
      if WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0:
        return ("interrupted by service stop", result.fresh, false, true)
    result.status = $result.fresh & " new"
  except CatchableError as e:
    result.status = "error: " & e.msg
    result.retry = true

# -- Main loop --------------------------------------------------------------------------------

proc schedulerBody() =
  let handles = [stopEvent, wakeEvent]
  try:
    storePrune() # e.g. articles that outlived retention_days while the service was stopped
    lastPruneTick = uint64(GetTickCount64())
    pruned = true
  except CatchableError as e: logLine("prune failed: " & e.msg)
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0:
    var failed = false
    var worked = false
    busyRetry = false
    try: worked = fetchPhase()
    except CatchableError as e:
      failed = true
      logLine("fetch phase failed: " & e.msg)
    var snap: AppSnapshot
    while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0 and takeDeliver(snap):
      worked = true
      let r = deliver(snap)
      discard CloseHandle(snap.token)
      if snap.notifyEvent != 0: discard CloseHandle(snap.notifyEvent)
      if r.tokenDead: expireToken(snap.appId)
      finishDeliver(snap.appId, r.status, r.fresh, r.retry)
      logLine(snap.appId & ": " & r.status)
    # Hand the TLS/parser pages back to the OS while idle (they fault back in on the next round);
    # a round that did nothing has nothing to hand back.
    if worked: discard SetProcessWorkingSetSize(GetCurrentProcess(), SIZE_T(-1), SIZE_T(-1))
    var ms = nextDeliverMs()
    try:
      let (due, feedMs) = storeDueFeeds()
      let feedWait = if due.len > 0: 0'i64 else: feedMs
      if feedWait >= 0 and (ms < 0 or feedWait < ms): ms = feedWait
    except CatchableError as e:
      failed = true
      logLine("schedule failed: " & e.msg)
    if busyRetry: ms = BusyRetryMs.int64   # the feeds are still due, which would otherwise make this a busy loop
    if failed: ms = max(ms, ErrorBackoffMs.int64)
    let timeout = if ms < 0: INFINITE else: DWORD(min(ms, 24'i64 * 3600 * 1000))
    discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, timeout)

proc schedulerMain(unused: int) {.thread.} =
  {.cast(gcsafe).}:
    schedulerBody()

var thread: Thread[int]

proc startScheduler*() = createThread(thread, schedulerMain, 0)
proc joinScheduler*() = joinThread(thread)
