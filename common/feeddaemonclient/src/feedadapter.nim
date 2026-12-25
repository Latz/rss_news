## Glue every program needs between the daemon's feeds.db / feed list and its own types, so the
## per-program daemonfeed.nim only maps fields. Nothing here talks to the pipe.
import std/times
import feedsdb, feedbackend

proc publishedRfc822*(article: DbArticle): string =
  fromUnix(article.publishedAt).utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"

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

proc updateKnown[T](feeds: var seq[T], entry: FeedEntry,
                    urlOf: proc (feed: T): string,
                    isEnabled: proc (feed: T): bool,
                    setEnabled: proc (feed: var T, enabled: bool),
                    fillName: proc (feed: var T, name: string): bool): tuple[known, changed: bool] =
  ## Brings the program's feeds with the entry's address in line with it.
  for feed in feeds.mitems:
    if urlOf(feed) != entry.url: continue
    result.known = true
    if entry.enabled and not isEnabled(feed): setEnabled(feed, true); result.changed = true
    if entry.name.len > 0 and fillName != nil and fillName(feed, entry.name): result.changed = true

proc adoptFeedList*[T](feeds: var seq[T], list: seq[FeedEntry],
                       urlOf: proc (feed: T): string,
                       isEnabled: proc (feed: T): bool,
                       setEnabled: proc (feed: var T, enabled: bool),
                       make: proc (url, name: string): T,
                       fillName: proc (feed: var T, name: string): bool = nil): bool =
  ## The daemon's list is authoritative in daemon mode: feeds it holds that the program lacks are added,
  ## enabled feeds it no longer holds are switched off. `fillName` (optional) adopts the daemon's name for a
  ## feed that has none and returns true if it changed something. True if anything changed.
  var urls: seq[string]
  for entry in list:
    urls.add entry.url
    let (known, changed) = updateKnown(feeds, entry, urlOf, isEnabled, setEnabled, fillName)
    if changed: result = true
    if not known and entry.enabled:
      feeds.add make(entry.url, entry.name)
      result = true
  for feed in feeds.mitems:
    if isEnabled(feed) and urlOf(feed) notin urls:
      setEnabled(feed, false)
      result = true
