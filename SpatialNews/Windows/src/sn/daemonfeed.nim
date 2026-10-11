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
    for l in lines(feedsPath()):
      if l.strip.replace(" ", "").toLowerAscii.endsWith("feeddaemon=never"): return true
  except IOError: discard

proc groupRows*(rows: seq[DbArticle]): OrderedTable[string, seq[RawItem]] =
  ## Newest first per feed, like a feed document lists its items.
  var byFeed = initOrderedTable[string, seq[DbArticle]]()
  for row in rows:
    if row.title.len > 0 and row.url.len > 0: byFeed.mgetOrPut(row.feedUrl, @[]).add row
  for url, list in byFeed.mpairs:
    list.sort(proc (a, b: DbArticle): int = cmp(b.publishedAt, a.publishedAt))
    for row in list:
      result.mgetOrPut(url, @[]).add RawItem(title: row.title, link: row.url, desc: row.summary,
                                             content: row.content, image: row.imageUrl, published: row.publishedAt)

proc toEntries*(feeds: seq[FeedDef]): seq[FeedEntry] =
  for f in feeds: result.add FeedEntry(url: f.url, name: f.name, enabled: true)

proc hostName(url: string): string =
  var h = url
  let p = h.find("://")
  if p >= 0: h = h[p + 3 .. ^1]
  h.split({'/', '?', ':'})[0]

proc newDaemonFeeds*(feeds: seq[FeedDef], list: seq[FeedEntry]): seq[FeedDef] =
  ## Enabled feeds the daemon holds and feeds.txt lacks (category News).
  for e in list:
    if not e.enabled: continue
    var known = false
    for f in feeds:
      if f.url == e.url: known = true
    if not known:
      result.add FeedDef(name: (if e.name.len > 0: e.name else: hostName(e.url)), category: "News", url: e.url)

proc appendFeeds*(added: seq[FeedDef]) =
  var s = ""
  for f in added: s.add f.name.replace("|", "/") & "|" & f.category & "|" & f.url & "\n"
  try:
    let fh = open(feedsPath(), fmAppend)
    defer: fh.close()
    fh.write s
  except IOError: discard
