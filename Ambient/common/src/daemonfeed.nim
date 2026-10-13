## GlanceNews's side of the feeddaemon link: rows of the daemon's feeds.db become HeadlineItems for the same
## cluster/merge step the own fetch uses, and feeds.txt travels both ways with the daemon's list.
## Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/os
import feedsdb, feedbackend, feedadapter
import types, feeds, config

const DaemonAppId* = "ambient"

proc daemonDbPath*(): string = appDir() / "feeds.db"

proc publisherName(row: DbArticle, feeds: seq[FeedSource]): string =
  ## The name in feeds.txt (as the own fetch shows it), else the feed's own title, else its URL.
  for f in feeds:
    if f.url == row.feedUrl and f.name.len > 0: return f.name
  if row.feedTitle.len > 0: row.feedTitle else: row.feedUrl

proc toHeadline*(row: DbArticle, nowT: int64, feeds: seq[FeedSource] = @[]): HeadlineItem =
  let title = cleanText(row.title)
  let publisher = publisherName(row, feeds)
  let date = if row.publishedAt <= 0 or row.publishedAt > nowT + 3600: nowT else: row.publishedAt
  HeadlineItem(id: row.url, title: title, summary: summarize(if row.summary.len > 0: row.summary else: row.content, title),
               url: row.url, publisher: publisher, pubTime: date, priority: priorityFromTitle(title),
               publishers: @[publisher])

proc toHeadlines*(rows: seq[DbArticle], nowT: int64, feeds: seq[FeedSource] = @[]): seq[HeadlineItem] =
  ## Daemon articles as headlines (rows without url or title are dropped).
  for row in rows:
    if row.url.len > 0 and row.title.len > 0: result.add row.toHeadline(nowT, feeds)

proc readDaemonItems*(afterRowid: int64, nowT: int64, feeds: seq[FeedSource] = @[], path = daemonDbPath()): tuple[items: seq[HeadlineItem], lastRowid: int64] =
  ## Everything the daemon delivered after `afterRowid`; the caller merges (duplicates are dropped there by id).
  let (rows, last) = drainDaemonRows(path, afterRowid)
  result.lastRowid = last
  result.items = toHeadlines(rows, nowT, feeds)

proc toEntries*(list: seq[FeedSource]): seq[FeedEntry] =
  for f in list: result.add FeedEntry(url: f.url, name: f.name, enabled: true)

proc adoptDaemonFeeds*(list: var seq[FeedSource], fromDaemon: seq[FeedEntry]): bool =
  ## Enabled feeds the daemon holds and feeds.txt lacks are appended. True if the list grew.
  let before = list.len
  for e in fromDaemon:
    if not e.enabled: continue
    var known = false
    for f in list:
      if f.url == e.url: known = true
    if not known: list.add FeedSource(name: (if e.name.len > 0: e.name else: e.url), url: e.url)
  list.len != before
