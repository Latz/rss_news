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
  BusyRetryMs = 5_000
  MinRefreshGapSec = 60   # a refresh asks one feed at most this often

proc notifyWake(ctx: int) {.nimcall, gcsafe.} =
  signalWake()

type BatchProc = proc (batch: seq[FeedResult]) {.closure.}

var lastPrune: MonoTime   # scheduler thread only
var pruned = false
var busyRetry = false     # scheduler thread only: set by fetchPhase when feedcore still had a fetch in flight

proc waitFetch(onBatch: BatchProc): bool =
  ## Blocks until feedcore has delivered every feed (true) or the deadline / a stop request hits (false).
  ## Results are handed to `onBatch` as they come in, so a slow host does not hold back the others.
  let started = getMonoTime()
  var stopSeen: MonoTime
  var stopped = false
  while true:
    let batch = pollPartialResults()
    if batch.len > 0: onBatch(batch)
    let (ready, _) = pollResults()
    if ready:
      let rest = pollPartialResults() # sent before the final list, so nothing is left behind
      if rest.len > 0: onBatch(rest)
      return true
    let now = getMonoTime()
    if not stopped and stopping():
      stopped = true
      stopSeen = now
    if stopped and (now - stopSeen).inMilliseconds > StopGraceMs: return false
    if (now - started).inMilliseconds > CycleDeadlineMs: return false
    sleepUnlessWoken(250)
    if stopped: sleep(200)

when defined(linux) and not defined(musl):
  proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}
  proc mallopt(param, value: cint): cint {.importc, header: "<malloc.h>".}
  var M_ARENA_MAX {.importc, header: "<malloc.h>".}: cint

proc limitArenas*() =
  ## glibc gives every thread its own malloc arena; the fetch workers would leave up to 8 of them behind.
  when declared(M_ARENA_MAX): discard mallopt(M_ARENA_MAX, 2)

proc trimHeap() =
  ## Hands freed heap pages (TLS and parser buffers of a fetch round) back to the OS while idle.
  when declared(malloc_trim): discard malloc_trim(0)

proc ms(since: MonoTime): int64 = (getMonoTime() - since).inMilliseconds

proc fetchPhase(): bool =
  ## true if feeds were fetched (the idle round can then skip the heap trim).
  let (due, _) = storeDueFeeds()
  if due.len == 0: return false
  var urls: seq[string]
  let days = retentionDays()
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: int(maxAgeSeconds(days)),
                           notFoundThreshold: 8, baseIntervalSec: 900, userAgent: UserAgent, maxWorkers: 6,
                           jitterPercent: 10, streamResults: true)
  var forced = 0
  let statePath = dataDir() / "feedstate.json"
  var t = getMonoTime()
  var states = loadFeedStates(statePath)
  for d in due:
    urls.add d.url
    policy.feedIntervalSec[d.url] = d.intervalSec
    # a new subscription or an explicit refresh ignores that feed's backoff (and its disabled flag),
    # not the backoff of the other feeds in this cycle. It never overrides a server's 429/503 (Retry-After)
    # and asks a feed at most once per MinRefreshGapSec, however often clients refresh.
    if d.forced:
      var st = states.getOrDefault(d.url, defaultFeedState())
      let now = getTime()
      let hold = if st.lastStatus in [429, 503]: st.nextEligibleCheck else: fromUnix(0)
      let earliest = max(hold, st.lastCheckedAt + initDuration(seconds = MinRefreshGapSec))
      if earliest > now:
        st.nextEligibleCheck = max(st.nextEligibleCheck, earliest)
      else:
        inc forced
        st.nextEligibleCheck = fromUnix(0)
        st.disabled = false
      states[d.url] = st
  logLine("fetching " & $urls.len & " feed(s)" & (if forced > 0: " (" & $forced & " forced)" else: ""))
  let seen = storeKnownKeys()
  let loadMs = ms(t)
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  discard pollPartialResults()
  if not fetchAllAsync(urls, states, seen, policy, notifyWake, 0):
    logLine("fetcher busy, retrying in " & $(BusyRetryMs div 1000) & " s", lvWarn)
    busyRetry = true   # not touched: the feeds stay due, the main loop waits BusyRetryMs instead of spinning
    return false
  var stats: FetchStats
  var done: seq[FeedResult]
  var ingestMs = 0'i64
  t = getMonoTime()
  let complete = waitFetch(proc (batch: seq[FeedResult]) =
    let ti = getMonoTime()
    for r in batch: states[r.url] = r.newState
    let part = storeIngest(batch)
    done.add batch
    stats.merge part
    if part.fresh > 0: bumpData()
    ingestMs += ms(ti))
  let fetchMs = ms(t) - ingestMs
  if not complete: logLine("fetch timed out or interrupted after " & $done.len & " of " & $urls.len & " feed(s)", lvWarn)
  t = getMonoTime()
  storeTouch(urls) # feeds feedcore skipped (backoff) are also "done" for this interval
  saveFeedStates(pruneFeedStates(states, storeActiveUrls()), statePath)
  let saveMs = ms(t)
  t = getMonoTime()
  # retention is in days: once an hour is plenty (the daemon also prunes at start)
  if not pruned or ms(lastPrune) > 3_600_000:
    storePrune()
    lastPrune = getMonoTime()
    pruned = true
  let pruneMs = ms(t)
  for r in done:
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
    logLine(line, if r.ok: lvInfo else: lvWarn)
  var msg = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: msg.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  if done.len < urls.len: msg.add ", " & $(urls.len - done.len) & " skipped (backoff)"
  logLine(msg & ", " & $stats.fresh & " new article(s); ms: load " & $loadMs & ", fetch " & $fetchMs &
          ", ingest " & $ingestMs & ", save " & $saveMs & ", prune " & $pruneMs)
  true

proc retryFailed() =
  ## The network just came (back): feeds that failed while it was down are retried now instead of
  ## after their interval and the growing error backoff. Disabled feeds (repeated 404) stay as they are.
  var urls: seq[string]
  for url, st in loadFeedStates(dataDir() / "feedstate.json"):
    if st.consecutiveErrorCount > 0 and not st.disabled and
       not (st.lastStatus in [429, 503] and st.nextEligibleCheck > getTime()): urls.add url
  if urls.len == 0: return
  let n = storeForceUrls(urls)
  if n > 0: logLine("network is up: retrying " & $n & " failed feed(s)")

proc schedulerBody() =
  try:
    storePrune() # e.g. articles that outlived retention_days while the daemon was stopped
    lastPrune = getMonoTime()
    pruned = true
  except CatchableError as e: logLine("prune failed: " & e.msg, lvError)
  while not stopping():
    var failed = false
    var worked = false
    busyRetry = false
    markBusy()
    if takeNetUp():
      sleepUnlessWoken(2000, wake = false) # let the address/route/DNS settle, then forget the burst of events
      drainNetlink()
      discard takeNetUp()
      try: retryFailed()
      except CatchableError as e: logLine("retry after network change failed: " & e.msg, lvError)
    try: worked = fetchPhase()
    except CatchableError as e:
      failed = true
      logLine("fetch phase failed: " & e.msg, lvError)
    if worked: trimHeap()
    var ms = -1'i64
    try:
      let (due, feedMs) = storeDueFeeds()
      ms = if due.len > 0: 0'i64 else: feedMs
    except CatchableError as e:
      failed = true
      logLine("schedule failed: " & e.msg, lvError)
    if busyRetry: ms = BusyRetryMs.int64   # the feeds are still due, which would otherwise make this a busy loop
    if failed: ms = max(ms, ErrorBackoffMs.int64)
    markIdle()
    if ms != 0: sleepUnlessWoken(if ms < 0: -1 else: min(ms, 24'i64 * 3600 * 1000))

proc schedulerMain(unused: int) {.thread.} =
  {.cast(gcsafe).}:
    schedulerBody()

var thread: Thread[int]

proc startScheduler*() = createThread(thread, schedulerMain, 0)
proc joinScheduler*() = joinThread(thread)
