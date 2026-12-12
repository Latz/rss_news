## Feed refresh: feedcore's threaded fetcher, results stored via ingest. The per-feed HTTP/backoff state
## (FeedState) lives in a JSON file next to the database (feedcore/statestore); feed.last_fetch / feed.error are for display.
import std/[tables, sets, times]
import feedcore/[fetcher, statestore]
import store, ingest

export fetcher.NotifyProc

type RefreshOutcome* = object
  newStories*, feedsOk*, feedsFailed*: int

var runStates: Table[string, FeedState]   # the states handed to the running cycle; the UI thread owns them
var statePath: string
var applied: HashSet[string]   # urls whose result was already stored from the stream
var partial: RefreshOutcome    # what the stream stored so far in this cycle

proc defaultPolicy*(manual = false, workers = 16): FetchPolicy =
  FetchPolicy(timeoutSec: 20, maxItemsPerFeed: 200, maxAgeSeconds: 0, bypassSchedule: manual, bypassDisabled: manual,
              notFoundThreshold: 3, baseIntervalSec: 30 * 60, userAgent: "FeedMatrix/0.1", maxWorkers: workers, jitterPercent: 10, streamResults: true)

proc feedUrls(db: PDb): seq[string] =
  let st = db.prepare("SELECT url FROM feed ORDER BY id")
  defer: finalize(st)
  while st.step(): result.add st.colText(0)

proc storedKeys(db: PDb): HashSet[string] =
  ## guid_keys of all stories: feedcore uses them to tell a 200 without news from one with news (quiet-feed backoff).
  let st = db.prepare("SELECT guid_key FROM story")
  defer: finalize(st)
  while st.step(): result.incl st.colText(0)

proc applyResults*(db: PDb, results: openArray[FeedResult], now = getTime()): RefreshOutcome =
  ## Stores items and the outcome per feed. Feeds unknown to the database (removed meanwhile) are skipped.
  let find = db.prepare("SELECT id, title FROM feed WHERE url = ?1")
  let upd = db.prepare("UPDATE feed SET last_fetch = ?2, error = ?3, title = ?4, fetched_by = 'feedmatrix' WHERE id = ?1")
  defer: finalize(find); finalize(upd)
  for r in results:
    find.reset(); find.bindText(1, r.url)
    if not find.step(): continue
    let id = find.colInt(0)
    var title = find.colText(1)
    if r.ok:
      if title.len == 0 and r.items.len > 0: title = r.items[0].feedTitle
      result.newStories += db.ingestItems(id, r.url, r.items, now)
      inc result.feedsOk
    else:
      inc result.feedsFailed
    upd.reset()
    upd.bindInt(1, id); upd.bindInt(2, now.toUnix()); upd.bindText(3, if r.ok: "" else: r.error); upd.bindText(4, title)
    discard upd.step()

proc startRefresh*(db: PDb, stateFile: string, policy = defaultPolicy(), notify: NotifyProc = nil, context = 0): bool =
  ## Starts a background cycle over all feeds; false while the previous one is not collected yet.
  statePath = stateFile
  applied.clear(); partial = RefreshOutcome()
  runStates = loadFeedStates(stateFile)
  fetchAllAsync(feedUrls(db), runStates, storedKeys(db), policy, notify, context)

proc add(a: var RefreshOutcome, b: RefreshOutcome) =
  a.newStories += b.newStories; a.feedsOk += b.feedsOk; a.feedsFailed += b.feedsFailed

proc storeStreamed(db: PDb): int =
  ## Stores the feeds that finished since the last call; returns how many.
  let fresh = pollPartialResults()
  if fresh.len == 0: return
  partial.add db.applyResults(fresh)
  for r in fresh: applied.incl r.url; runStates[r.url] = r.newState
  fresh.len

proc pollRefresh*(db: PDb): tuple[ready: bool, changed: bool, outcome: RefreshOutcome] =
  ## Non-blocking, call from the UI loop: stores what came in (changed = something new to show); ready once the
  ## cycle is done, then outcome is the whole cycle's and the feed states are saved.
  result.changed = db.storeStreamed() > 0
  let polled = pollResults()
  if not polled.ready:
    result.outcome = partial
    return
  var rest: seq[FeedResult]
  for r in polled.results:
    if r.url notin applied: rest.add r
  result.changed = result.changed or rest.len > 0
  partial.add db.applyResults(rest)
  for r in rest: runStates[r.url] = r.newState
  saveFeedStates(pruneFeedStates(runStates, feedUrls(db)), statePath)
  result.ready = true
  result.outcome = partial
