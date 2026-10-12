## The one thread that works. Two phases per round:
##   fetch    every subscribed feed that is due is fetched (once per URL, whoever subscribed) and stored
##            in the daemon's own store. Needs no user identity, so it runs for feeds of apps that are
##            not running, or whose user is logged off.
##   deliver  for each app that has an identity token, new articles from the store are copied into its
##            own database, impersonating that user.
## feedcore's fetcher keeps its state in process globals (one fetch in flight at a time), which is why
## everything runs here. Idle cost is zero: with nothing due the thread sleeps in
## WaitForMultipleObjects(INFINITE), otherwise exactly until the next feed or delivery is due.
import std/[tables, os, json, strutils, sequtils]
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

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  discard SetEvent(cast[HANDLE](ctx))

proc waitFetch(): tuple[ok: bool, results: seq[FeedResult]] =
  ## Blocks until feedcore delivers (or the deadline / a service stop). `wakeEvent` is shared with
  ## register/unregister, so wake-ups that are not the fetch are simply ignored.
  let handles = [stopEvent, wakeEvent]
  let started = uint64(GetTickCount64())
  var stopSeen = 0'u64
  while true:
    let (ready, res) = pollResults()
    if ready: return (true, res)
    let now = uint64(GetTickCount64())
    if stopSeen == 0 and WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0: stopSeen = now
    if stopSeen != 0 and now - stopSeen > StopGraceMs: return (false, @[])
    if now - started > CycleDeadlineMs: return (false, @[])
    # stopEvent stays signalled once set, so after that only wakeEvent may be waited on
    if stopSeen != 0: discard WaitForSingleObject(wakeEvent, 200)
    else: discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, 1000)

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

proc fetchPhase() =
  let (due, _) = storeDueFeeds()
  if due.len == 0: return
  var urls: seq[string]
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: maxAgeSeconds(),
                           notFoundThreshold: 8, baseIntervalSec: FallbackIntervalSec, userAgent: userAgent(), maxWorkers: 6,
                           jitterPercent: 10)
  for d in due:
    urls.add d.url
    policy.feedIntervalSec[d.url] = d.intervalSec
    # a new subscription or an explicit refresh ignores per-feed backoff
    if d.forced:
      policy.bypassSchedule = true
      policy.bypassDisabled = true
  let statePath = dataDir() / "feedstate.json"
  var states = loadFeedStates(statePath)
  let seen = storeKnownUrls()
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  if not fetchAllAsync(urls, states, seen, policy, notifyWake, cast[int](wakeEvent)):
    logLine("fetcher busy, retrying after the feed interval")
    storeTouch(urls)
    return
  let (ok, results) = waitFetch()
  if not ok:
    logLine("fetch timed out or interrupted")
    storeTouch(urls)
    return
  for r in results: states[r.url] = r.newState
  let stats = storeIngest(results)
  storeTouch(urls) # feeds feedcore skipped (backoff) are also "done" for this interval
  saveFeedStates(pruneFeedStates(states, storeActiveUrls()), statePath)
  storePrune()
  var msg = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: msg.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  logLine(msg & ", " & $stats.fresh & " new article(s)")
  if stats.fresh > 0: scheduleDeliver()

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
  try: storePrune() # e.g. articles that outlived retention_days while the service was stopped
  except CatchableError as e: logLine("prune failed: " & e.msg)
  while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0:
    var failed = false
    try: fetchPhase()
    except CatchableError as e:
      failed = true
      logLine("fetch phase failed: " & e.msg)
    var snap: AppSnapshot
    while WaitForSingleObject(stopEvent, 0) != WAIT_OBJECT_0 and takeDeliver(snap):
      let r = deliver(snap)
      discard CloseHandle(snap.token)
      if snap.notifyEvent != 0: discard CloseHandle(snap.notifyEvent)
      if r.tokenDead: expireToken(snap.appId)
      finishDeliver(snap.appId, r.status, r.fresh, r.retry)
      logLine(snap.appId & ": " & r.status)
    # Hand the TLS/parser pages back to the OS while idle (they fault back in on the next round).
    discard SetProcessWorkingSetSize(GetCurrentProcess(), SIZE_T(-1), SIZE_T(-1))
    var ms = nextDeliverMs()
    try:
      let (due, feedMs) = storeDueFeeds()
      let feedWait = if due.len > 0: 0'i64 else: feedMs
      if feedWait >= 0 and (ms < 0 or feedWait < ms): ms = feedWait
    except CatchableError as e:
      failed = true
      logLine("schedule failed: " & e.msg)
    if failed: ms = max(ms, ErrorBackoffMs.int64)
    let timeout = if ms < 0: INFINITE else: DWORD(min(ms, 24'i64 * 3600 * 1000))
    discard WaitForMultipleObjects(2, cast[ptr HANDLE](unsafeAddr handles[0]), FALSE, timeout)

proc schedulerMain(unused: int) {.thread.} =
  {.cast(gcsafe).}:
    schedulerBody()

var thread: Thread[int]

proc startScheduler*() = createThread(thread, schedulerMain, 0)
proc joinScheduler*() = joinThread(thread)
