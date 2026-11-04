## PaperCut's side of the feeddaemon link. PaperCut has no long-running fetch loop, only the press that builds an
## edition on a worker thread (or headless via --generate), so there is no feedlink thread: the press asks the
## daemon right when it needs articles. The daemon holds the feeds and keeps fetching while PaperCut is closed;
## its deliveries sit in PaperCut's feeds.db, from which the articles of the last days become RawItems for the
## same editor step the own fetch feeds. No daemon, or nothing delivered yet: the press fetches itself.
import std/[os, strutils, algorithm, tables]
import feedsdb, feedbackend, feedadapter
import store, feed

const
  DaemonAppId* = "papercut"
  DaemonLabel* = "Feed-Daemon"
  BuiltinLabel* = "Eingebauter Abruf"
  PerFeedMax = 30                  # the own parser keeps the 30 newest items of a feed as well

proc daemonDbPath*(): string = dataDir() / "feeds.db"

proc toEntries*(feeds: seq[FeedSource]): seq[FeedEntry] =
  for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: true)

proc hostName(url: string): string =
  var h = url
  let schemeEnd = h.find("://")
  if schemeEnd >= 0: h = h[schemeEnd + 3 .. ^1]
  h = h.split({'/', '?', ':'})[0]
  if h.startsWith("www."): h = h[4 .. ^1]
  h

proc toRawItems*(rows: seq[DbArticle], names: Table[string, string]): seq[RawItem] =
  ## Per feed the newest PerFeedMax rows, ranked by position like the own parser does.
  var byFeed = initOrderedTable[string, seq[DbArticle]]()
  for row in rows:
    if row.url.len > 0 and row.title.len > 0: byFeed.mgetOrPut(row.feedUrl, @[]).add row
  for url, list in byFeed.mpairs:
    list.sort(proc (left, right: DbArticle): int = cmp(right.publishedAt, left.publishedAt))
    if list.len > PerFeedMax: list.setLen(PerFeedMax)
    let name = if names.getOrDefault(url).len > 0: names[url]
               elif list[0].feedTitle.len > 0: list[0].feedTitle
               else: hostName(url)
    for i, row in list:
      result.add RawItem(title: row.title, link: row.url, teaser: row.summary, content: row.content,
                         imageUrl: row.imageUrl, publisher: name, published: row.publishedAt,
                         feedRank: i, feedSize: list.len)

proc daemonItems*(settings: Settings): tuple[items: seq[RawItem], reason: string] =
  ## Articles from the daemon, or no items and the reason why not (the press then fetches itself).
  if settings.feedDaemon.toLowerAscii == "never": return (@[], "Daemon abgeschaltet")
  let backend = newDaemonBackend(DaemonAppId, dataDir(), 60, 0, 1440)
  var why = backend.ping()
  if why.len == 0: why = backend.engage(toEntries(settings.feeds))   # register; hands the feed list over once
  if why.len > 0: return (@[], why)
  var names = initTable[string, string]()
  for i in backend.listFeeds():
    if i.name.len > 0: names[i.url] = i.name
  let (rows, last) = drainDaemonRows(daemonDbPath(), 0)
  if rows.len == 0: return (@[], "Daemon hat noch nichts geliefert")
  result.items = toRawItems(rows, names)
  # the rows are in PaperCut's own feeds.db, so the daemon may drop its copy
  backend.acknowledge(last)
