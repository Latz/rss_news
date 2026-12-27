## One background cycle over all feeds: start it, poll it from the UI loop, save the feed states at its end.
##
## Input:  the open database (feed addresses, known story keys), the path of the feed state file, a FetchPolicy; the feeds
##         from the network.
## Output: new stories and feed outcomes in the database, the saved feed state file, and per poll what changed and the
##         RefreshOutcome so far.
import std/[tables, sets]
import feedcore/[fetcher, statestore]
import ../store/store, policy, results

var runStates: Table[string, FeedState]   # the states handed to the running cycle; the UI thread owns them
var statePath: string
var applied: HashSet[string]   # urls whose result was already stored from the stream
var partial: RefreshOutcome    # what the stream stored so far in this cycle

proc feedUrls(db: PDb): seq[string] =
  ## The addresses of all feeds.
  ## Input:  db: the store
  ## Output: the addresses in the order the feeds were added
  let st = db.prepare("SELECT url FROM feed ORDER BY id")
  defer: finalize(st)
  while st.step(): result.add st.colText(0)

proc storedKeys(db: PDb): HashSet[string] =
  ## guid_keys of all stories: feedcore uses them to tell a 200 without news from one with news (quiet-feed backoff).
  ## Input:  db: the store
  ## Output: the keys
  let st = db.prepare("SELECT guid_key FROM story")
  defer: finalize(st)
  while st.step(): result.incl st.colText(0)

proc startRefresh*(db: PDb, stateFile: string, policy = defaultPolicy(), notify: NotifyProc = nil, context = 0): bool =
  ## Starts a background cycle over all feeds; false while the previous one is not collected yet.
  ## Input:  db: the store; stateFile: path of the file with the HTTP caching state; policy: how to fetch; notify, context:
  ##         called with `context` from the fetch thread
  ## Output: true: started
  statePath = stateFile
  applied.clear(); partial = RefreshOutcome()
  runStates = loadFeedStates(stateFile)
  fetchAllAsync(feedUrls(db), runStates, storedKeys(db), policy, notify, context)

proc add(a: var RefreshOutcome, b: RefreshOutcome) =
  ## Adds up two results.
  ## Input:  a, b: the counts
  ## Output: the sums in `a`
  a.newStories += b.newStories; a.feedsOk += b.feedsOk; a.feedsFailed += b.feedsFailed

proc storeStreamed(db: PDb): int =
  ## Stores the feeds that finished since the last call; returns how many.
  ## Input:  db: the store
  ## Output: the number; the stories in the store, `partial`, `applied` and `runStates` updated
  let fresh = pollPartialResults()
  if fresh.len == 0: return
  partial.add db.applyResults(fresh)
  for r in fresh: applied.incl r.url; runStates[r.url] = r.newState
  fresh.len

proc pollRefresh*(db: PDb): tuple[ready: bool, changed: bool, outcome: RefreshOutcome] =
  ## Non-blocking, call from the UI loop: stores what came in (changed = something new to show); ready once the
  ## cycle is done, then outcome is the whole cycle's and the feed states are saved.
  ## Input:  db: the store
  ## Output: ready, changed and outcome as above; until ready the outcome so far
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
