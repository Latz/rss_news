## The one thread that fetches. Every subscribed feed that is due is fetched once per URL (whoever
## subscribed) and stored in the daemon's store; clients then pull the articles (server.nim) and
## the push streams are told that there is news. feedcore's fetcher keeps its state in process
## globals (one fetch in flight at a time), which is why everything runs on this thread.
import std/[tables, os, times, monotimes]
import feedcore/[fetcher, types, statestore]
import ./[common, feedstore]

const
  FetchTimeoutSec = 15
  CycleDeadlineMs = 10 * 60 * 1000
  StopGraceMs = 20_000
  ErrorBackoffMs = 30_000
  BusyRetryMs = 5_000
  MinRefreshGapSec = 60   # a refresh asks one feed at most this often

proc notifyWake(notifyContext: int) {.nimcall, gcsafe.} =
  discard notifyContext
  signalWake()

type BatchProc = proc (batch: seq[FeedResult]) {.closure.}

var lastPrune: MonoTime   # scheduler thread only
var pruned = false
var busyRetry = false     # scheduler thread only: set by fetchPhase when feedcore still had a fetch in flight

proc waitFetch(onBatch: BatchProc): bool =
  ## Blocks until feedcore has delivered every feed (true) or the deadline / a stop request hits (false).
  ## Results are handed to `onBatch` as they come in, so a slow host does not hold back the others.
  let startedAt = getMonoTime()
  var stopSeenAt: MonoTime
  var stopRequested = false
  while true:
    let batch = pollPartialResults()
    if batch.len > 0: onBatch(batch)
    let (ready, _) = pollResults()
    if ready:
      let remainingBatch = pollPartialResults() # sent before the final list, so nothing is left behind
      if remainingBatch.len > 0: onBatch(remainingBatch)
      return true
    let now = getMonoTime()
    if not stopRequested and stopping():
      stopRequested = true
      stopSeenAt = now
    if stopRequested and (now - stopSeenAt).inMilliseconds > StopGraceMs: return false
    if (now - startedAt).inMilliseconds > CycleDeadlineMs: return false
    sleepUnlessWoken(250)
    if stopRequested: sleep(200)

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

proc elapsedMs(since: MonoTime): int64 = (getMonoTime() - since).inMilliseconds

proc fetchPhase(): bool =
  ## true if feeds were fetched (the idle round can then skip the heap trim).
  let (due, _) = storeDueFeeds()
  if due.len == 0: return false
  var urls: seq[string]
  let keepDays = retentionDays()
  var policy = FetchPolicy(timeoutSec: FetchTimeoutSec, maxItemsPerFeed: 60, maxAgeSeconds: int(maxAgeSeconds(keepDays)),
                           notFoundThreshold: 8, baseIntervalSec: 900, userAgent: UserAgent, maxWorkers: 6,
                           jitterPercent: 10, streamResults: true)
  var forcedCount = 0
  let statePath = dataDir() / "feedstate.json"
  var phaseStart = getMonoTime()
  var feedStates = loadFeedStates(statePath)
  for dueFeed in due:
    urls.add dueFeed.url
    policy.feedIntervalSec[dueFeed.url] = dueFeed.intervalSec
    if dueFeed.maxIntervalSec > 0: policy.feedMaxIntervalSec[dueFeed.url] = dueFeed.maxIntervalSec
    # a new subscription or an explicit refresh ignores that feed's backoff (and its disabled flag),
    # not the backoff of the other feeds in this cycle. It never overrides a server's 429/503 (Retry-After)
    # and asks a feed at most once per MinRefreshGapSec, however often clients refresh.
    if dueFeed.forced:
      var feedState = feedStates.getOrDefault(dueFeed.url, defaultFeedState())
      let now = getTime()
      let retryAfterHold = if feedState.lastStatus in [429, 503]: feedState.nextEligibleCheck else: fromUnix(0)
      let earliestNextCheck = max(retryAfterHold, feedState.lastCheckedAt + initDuration(seconds = MinRefreshGapSec))
      if earliestNextCheck > now:
        feedState.nextEligibleCheck = max(feedState.nextEligibleCheck, earliestNextCheck)
      else:
        inc forcedCount
        feedState.nextEligibleCheck = fromUnix(0)
        feedState.disabled = false
      feedStates[dueFeed.url] = feedState
  logLine("fetching " & $urls.len & " feed(s)" & (if forcedCount > 0: " (" & $forcedCount & " forced)" else: ""))
  let seenKeys = storeKnownKeys()
  let loadMs = elapsedMs(phaseStart)
  discard pollResults() # drop the leftovers of a cycle that was abandoned at its deadline
  discard pollPartialResults()
  if not fetchAllAsync(urls, feedStates, seenKeys, policy, notifyWake, 0):
    logLine("fetcher busy, retrying in " & $(BusyRetryMs div 1000) & " s", lvWarn)
    busyRetry = true   # not touched: the feeds stay due, the main loop waits BusyRetryMs instead of spinning
    return false
  var stats: FetchStats
  var completedResults: seq[FeedResult]
  var ingestMs = 0'i64
  phaseStart = getMonoTime()
  let allDelivered = waitFetch(proc (batch: seq[FeedResult]) =
    let batchStart = getMonoTime()
    for feedResult in batch: feedStates[feedResult.url] = feedResult.newState
    let batchStats = storeIngest(batch)
    completedResults.add batch
    stats.merge batchStats
    if batchStats.fresh > 0: bumpData()
    ingestMs += elapsedMs(batchStart))
  let fetchMs = elapsedMs(phaseStart) - ingestMs
  if not allDelivered: logLine("fetch timed out or interrupted after " & $completedResults.len & " of " & $urls.len & " feed(s)", lvWarn)
  phaseStart = getMonoTime()
  storeNoteRun(completedResults, stats)
  storeTouch(urls) # feeds feedcore skipped (backoff) are also "done" for this interval
  saveFeedStates(pruneFeedStates(feedStates, storeActiveUrls()), statePath)
  let saveMs = elapsedMs(phaseStart)
  phaseStart = getMonoTime()
  # retention is in days: once an hour is plenty (the daemon also prunes at start)
  if not pruned or elapsedMs(lastPrune) > 3_600_000:
    storePrune()
    lastPrune = getMonoTime()
    pruned = true
  let pruneMs = elapsedMs(phaseStart)
  for feedResult in completedResults:
    var line = "feed " & feedResult.url & ": "
    if not feedResult.ok:
      line.add "FAILED: " & feedResult.error & " (http " & $feedResult.newState.lastStatus & ", errors in a row: " &
               $(feedResult.newState.consecutiveErrorCount + feedResult.newState.consecutive404Count) & ")"
      if feedResult.newState.disabled: line.add ", disabled after repeated 404"
    elif feedResult.notModified: line.add "unchanged (304)"
    else: line.add "ok, " & $stats.freshByUrl.getOrDefault(feedResult.url, 0) & " new"
    if feedResult.ok:
      let minutesUntilNextCheck = max(0, int((feedResult.newState.nextEligibleCheck - getTime()).inSeconds) div 60)
      line.add ", next check in ~" & $minutesUntilNextCheck & " min (quiet polls: " & $feedResult.newState.consecutiveNoChangeCount & ")"
    logLine(line, if feedResult.ok: lvInfo else: lvWarn)
  var summaryMessage = "fetched " & $urls.len & " feed(s): " & $stats.feedsOk & " ok"
  if stats.feedsFailed > 0: summaryMessage.add ", " & $stats.feedsFailed & " failed (" & stats.firstError & ")"
  if completedResults.len < urls.len: summaryMessage.add ", " & $(urls.len - completedResults.len) & " skipped (backoff)"
  logLine(summaryMessage & ", " & $stats.fresh & " new article(s); ms: load " & $loadMs & ", fetch " & $fetchMs &
          ", ingest " & $ingestMs & ", save " & $saveMs & ", prune " & $pruneMs)
  true

proc retryFailed() =
  ## The network just came (back): feeds that failed while it was down are retried now instead of
  ## after their interval and the growing error backoff. Disabled feeds (repeated 404) stay as they are.
  var urls: seq[string]
  for url, feedState in loadFeedStates(dataDir() / "feedstate.json"):
    if feedState.consecutiveErrorCount > 0 and not feedState.disabled and
       not (feedState.lastStatus in [429, 503] and feedState.nextEligibleCheck > getTime()): urls.add url
  if urls.len == 0: return
  let retriedCount = storeForceUrls(urls)
  if retriedCount > 0: logLine("network is up: retrying " & $retriedCount & " failed feed(s)")

proc schedulerBody() =
  try:
    storePrune() # e.g. articles that outlived retention_days while the daemon was stopped
    lastPrune = getMonoTime()
    pruned = true
  except CatchableError as error: logLine("prune failed: " & error.msg, lvError)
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
      except CatchableError as error: logLine("retry after network change failed: " & error.msg, lvError)
    try: worked = fetchPhase()
    except CatchableError as error:
      failed = true
      logLine("fetch phase failed: " & error.msg, lvError)
    if worked: trimHeap()
    var sleepMs = -1'i64
    try:
      let (due, nextDueInMs) = storeDueFeeds()
      sleepMs = if due.len > 0: 0'i64 else: nextDueInMs
    except CatchableError as error:
      failed = true
      logLine("schedule failed: " & error.msg, lvError)
    if busyRetry: sleepMs = BusyRetryMs.int64   # the feeds are still due, which would otherwise make this a busy loop
    if failed: sleepMs = max(sleepMs, ErrorBackoffMs.int64)
    markIdle()
    if sleepMs != 0: sleepUnlessWoken(if sleepMs < 0: -1 else: min(sleepMs, 24'i64 * 3600 * 1000))

proc schedulerMain(unused: int) {.thread.} =
  discard unused
  {.cast(gcsafe).}:
    schedulerBody()

var schedulerThread: Thread[int]

proc startScheduler*() = createThread(schedulerThread, schedulerMain, 0)
proc joinScheduler*() = joinThread(schedulerThread)
