## SpatialNews's side of the feeddaemon link: rows of the daemon's feeds.db become the RawItems the own fetch
## yields (per feed, newest first, so the feed rank means the same), and feeds.txt travels both ways with the
## daemon's list. Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[os, strutils, tables, algorithm]
import feedsdb, feedbackend
import feedparse, workers

const DaemonAppId* = "spatialnews"

proc daemonDbPath*(): string = getAppDir() / "feeds.db"

proc feedsPath(): string = getAppDir() / "feeds.txt"

proc feedDaemonNever*(): bool =
  ## `feedDaemon=never` anywhere in feeds.txt (e.g. as a comment line) keeps SpatialNews off the feeddaemon.
  try:
    for line in lines(feedsPath()):
      if line.strip.replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true
  except IOError: discard

proc groupRows*(rows: seq[DbArticle]): OrderedTable[string, seq[RawItem]] =
  ## Newest first per feed, like a feed document lists its items.
  var byFeed = initOrderedTable[string, seq[DbArticle]]()
  for row in rows:
    if row.title.len > 0 and row.url.len > 0: byFeed.mgetOrPut(row.feedUrl, @[]).add row
  for url, list in byFeed.mpairs:
    list.sort(proc (left, right: DbArticle): int = cmp(right.publishedAt, left.publishedAt))
    for row in list:
      result.mgetOrPut(url, @[]).add RawItem(title: row.title, link: row.url, desc: row.summary,
                                             content: row.content, image: row.imageUrl, published: row.publishedAt)

proc toEntries*(feeds: seq[FeedDef]): seq[FeedEntry] =
  for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: true)

proc hostName(url: string): string =
  var h = url
  let schemeEnd = h.find("://")
  if schemeEnd >= 0: h = h[schemeEnd + 3 .. ^1]
  h.split({'/', '?', ':'})[0]

proc newDaemonFeeds*(feeds: seq[FeedDef], list: seq[FeedEntry]): seq[FeedDef] =
  ## Enabled feeds the daemon holds and feeds.txt lacks (category News).
  for entry in list:
    if not entry.enabled: continue
    var known = false
    for feed in feeds:
      if feed.url == entry.url: known = true
    if not known:
      result.add FeedDef(name: (if entry.name.len > 0: entry.name else: hostName(entry.url)), category: "News", url: entry.url)

proc appendFeeds*(added: seq[FeedDef]) =
  var text = ""
  for feed in added: text.add feed.name.replace("|", "/") & "|" & feed.category & "|" & feed.url & "\n"
  try:
    let file = open(feedsPath(), fmAppend)
    defer: file.close()
    file.write text
  except IOError: discard
