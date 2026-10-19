## Glue every program needs between the daemon's feeds.db / feed list and its own types, so the
## per-program daemonfeed.nim only maps fields. Nothing here talks to the pipe.
import std/times
import feedsdb, feedbackend

proc publishedRfc822*(a: DbArticle): string =
  fromUnix(a.publishedAt).utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"

const DrainChunk = 5000   # = readArticles' default limit

proc drainDaemonRows*(path: string, afterRowid: int64): tuple[rows: seq[DbArticle], lastRowid: int64] =
  ## Everything the daemon delivered after `afterRowid`; the caller merges (duplicates are dropped there).
  result.lastRowid = afterRowid
  while true:   # readArticles returns at most one chunk: go on until the DB has nothing newer
    let chunk = readArticles(path, result.lastRowid)
    for row in chunk:
      result.rows.add row
      result.lastRowid = max(result.lastRowid, row.rowid)
    if chunk.len < DrainChunk: break

proc adoptFeedList*[T](feeds: var seq[T], list: seq[FeedEntry],
                       urlOf: proc (f: T): string,
                       isEnabled: proc (f: T): bool,
                       setEnabled: proc (f: var T, on: bool),
                       make: proc (url, name: string): T,
                       fillName: proc (f: var T, name: string): bool = nil): bool =
  ## The daemon's list is authoritative in daemon mode: feeds it holds that the program lacks are added,
  ## enabled feeds it no longer holds are switched off. `fillName` (optional) adopts the daemon's name for a
  ## feed that has none and returns true if it changed something. True if anything changed.
  var urls: seq[string]
  for e in list:
    urls.add e.url
    var known = false
    for f in feeds.mitems:
      if urlOf(f) != e.url: continue
      known = true
      if e.enabled and not isEnabled(f): setEnabled(f, true); result = true
      if e.name.len > 0 and fillName != nil and fillName(f, e.name): result = true
    if not known and e.enabled:
      feeds.add make(e.url, e.name)
      result = true
  for f in feeds.mitems:
    if isEnabled(f) and urlOf(f) notin urls:
      setEnabled(f, false)
      result = true
