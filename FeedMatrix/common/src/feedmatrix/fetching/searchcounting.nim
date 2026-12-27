## The unread counts of the saved searches. A search over many stories takes up to 0.2 s, so a thread with its own database
## connection does it.
##
## Input:  savedSearches and searchesStale from the shared state (set by a refresh and whenever a story was read or unread).
## Output: searchCounts and the counts of the rows under / SEARCH in SOURCES.
import std/[os, sets, tables]
import store/store, queries/queries
import win
import ../state/state, ../model/model

type
  Job = object
    path: string
    window: int
    searches: seq[tuple[id: int64, match: string]]
  Counts = object
    ok: bool
    counts: Table[int64, int]     # by the search's id; 0: / SEARCH itself, a story found by several searches once

var
  jobs: Channel[Job]
  results: Channel[Counts]
  worker: Thread[void]
  started, counting = false

proc countSearches(job: Job): Counts =
  let db = openDb(job.path, readOnly = true)
  defer: close(db)
  var all: HashSet[int64]
  for search in job.searches:
    let ids = db.unreadIds(match = search.match)
    result.counts[search.id] = ids.len
    for id in ids: all.incl id
  result.counts[0] = all.len
  result.ok = true

proc work() {.thread.} =
  while true:
    # nimqc:ignore(sink/cast) reason="channels are made for this, the compiler cannot see it for a global"
    {.cast(gcsafe).}:
      let job = jobs.recv()
      results.send(try: countSearches(job) except CatchableError: Counts())   # failed: the old counts stay until the next change
      wakeContext(job.window)

proc takeCounts(done: Counts) =
  counting = false
  if not done.ok: return
  searchCounts = done.counts
  for row in nav.mitems:
    if row.kind in {nkSearches, nkSearch}: row.unread = searchCounts.getOrDefault(row.id)

proc countingSearches*(): bool = counting   ## the thread is at work (tests)

proc collectSearchCounts*() =
  ## Once per frame: takes the counts that are ready, and has them made again when they are out of date (one run at a time).
  if started:
    let done = results.tryRecv()
    if done.dataAvailable: takeCounts(done.msg)
  if not searchesStale or counting: return
  searchesStale = false
  if savedSearches.len == 0: return
  if not started:
    jobs.open()
    results.open()
    createThread(worker, work)
    started = true
  counting = true
  var job = Job(path: workDir / "feedmatrix.db", window: int(hwnd))
  for search in savedSearches: job.searches.add (search.id, matchText(search.words))
  jobs.send(job)
