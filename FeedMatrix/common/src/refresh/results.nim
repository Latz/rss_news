## Fetched results -> store: the stories via ingest, the outcome per feed.
##
## Input:  the open database and the fetcher's FeedResults.
## Output: new rows in the story table, last_fetch / error / title of the feeds; a RefreshOutcome with the counts.
import std/times
import feedcore/fetcher
import ../store/store, ../ingest/ingest

type RefreshOutcome* = object
  newStories*, feedsOk*, feedsFailed*: int

proc applyResults*(db: PDb, results: openArray[FeedResult], now = getTime()): RefreshOutcome =
  ## Stores items and the outcome per feed. Feeds unknown to the database (removed meanwhile) are skipped.
  ## Input:  db: the store; results: what the fetcher returned; now: the time of the fetch
  ## Output: the counts; stories and feed rows in the store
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
