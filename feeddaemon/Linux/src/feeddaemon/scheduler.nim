## The one thread that fetches. Every subscribed feed that is due is fetched once per URL (whoever
## subscribed) and stored in the daemon's store; clients then pull the articles (server.nim) and
## the push streams are told that there is news. feedcore's fetcher keeps its state in process
## globals (one fetch in flight at a time), which is why everything runs on this thread.
import std/[tables, os, times, monotimes]
import feedcore/[fetcher, types, statestore]
import ./[common, feedstore]

const
  UserAgent = "FeedDaemon/0.1"
  FetchTimeoutSec = 15
  CycleDeadlineMs = 10 * 60 * 1000
  StopGraceMs = 20_000
  ErrorBackoffMs = 30_000

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  signalWake()

proc waitFetch(): tuple[ok: bool, results: seq[FeedResult]] =
  ## Blocks until feedcore delivers (or the deadline / a stop request).
  let started = getMonoTime()
  var stopSeen: MonoTime
  var stopped = false
  while true:
    let (ready, res) = pollResults()
    if ready: return (true, res)
    let now = getMonoTime()
    if not stopped and stopping():
      stopped = true
      stopSeen = now
    if stopped and (now - stopSeen).inMilliseconds > StopGraceMs: return (false, @[])
    if (now - started).inMilliseconds > CycleDeadlineMs: return (false, @[])
    sleepUnlessWoken(1000, wake = false)
    if stopped: sleep(200)

proc fetchPhase() =
  let (due, _) = storeDueFeeds()
  if due.len == 0: return
  var urls: seq[string]
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: maxAgeSeconds(),
                           notFoundThreshold: 8, baseIntervalSec: 900, userAgent: UserAgent, maxWorkers: 6)
  var forced = 0
  for d in due:
    urls.add d.url
    policy.feedIntervalSec[d.url] = d.intervalSec
    # a new subscription or an explicit refresh ignores per-feed backoff
    if d.forced:
      inc forced
      policy.bypassSchedule = true
      policy.bypassDisabled = true
  logLine("fetching " & $urls.len & " feed(s)" & (if forced > 0: " (" & $forced & " forced)" else: ""))
  let statePath = dataDir() / "feedstate.json"
  var states = loadFeedStates(statePath)
  let seen = storeKnownKeys()
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  if not fetchAllAsync(urls, states, seen, policy, notifyWake, 0):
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
  for r in results:
    var line = "feed " & r.url & ": "
    if not r.ok:
      line.add "FAILED: " & r.error & " (http " & $r.newState.lastStatus & ", errors in a row: " &
               $(r.newState.consecutiveErrorCount + r.newState.consecutive404Count) & ")"
      if r.newState.disabled: line.add ", disabled after repeated 404"
    elif r.notModified: line.add "unchanged (304)"
    else: line.add "ok, " & $stats.freshByUrl.getOrDefault(r.url, 0) & " new"
    if r.ok:
      let waitMin = max(0, int((r.newState.nextEligibleCheck - getTime()).inSeconds) div 60)
      line.add ", next check in ~" & $waitMin & " min (quiet polls: " & $r.newState.consecutiveNoChangeCount & ")"
    logLine(line)
  var msg = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: msg.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  if results.len < urls.len: msg.add ", " & $(urls.len - results.len) & " skipped (backoff)"
  logLine(msg & ", " & $stats.fresh & " new article(s)")
  if stats.fresh > 0: bumpData()

proc schedulerBody() =
  try: storePrune() # e.g. articles that outlived retention_days while the daemon was stopped
  except CatchableError as e: logLine("prune failed: " & e.msg)
  while not stopping():
    var failed = false
    try: fetchPhase()
    except CatchableError as e:
      failed = true
      logLine("fetch phase failed: " & e.msg)
    var ms = -1'i64
    try:
      let (due, feedMs) = storeDueFeeds()
      ms = if due.len > 0: 0'i64 else: feedMs
    except CatchableError as e:
      failed = true
      logLine("schedule failed: " & e.msg)
    if failed: ms = max(ms, ErrorBackoffMs.int64)
    if ms != 0: sleepUnlessWoken(if ms < 0: -1 else: min(ms, 24'i64 * 3600 * 1000))

proc schedulerMain(unused: int) {.thread.} =
  {.cast(gcsafe).}:
    schedulerBody()

var thread: Thread[int]

proc startScheduler*() = createThread(thread, schedulerMain, 0)
proc joinScheduler*() = joinThread(thread)
