## DevFeed's side of the feeddaemon link: rows of the daemon's feeds.db go through the same storeItems step the own
## fetch uses (same guid dedupe, same ids, FTS index and item types), and the feed list travels both ways between
## the `feeds` table and the daemon. Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[os, tables, strutils]
import feedsdb, feedbackend, feedadapter
import store/db, net/feedparse

const DaemonAppId* = "devfeed"

proc daemonWorkDir*(): string = defaultDbPath().parentDir
proc daemonDbPath*(): string = daemonWorkDir() / "feeds.db"

proc toParsedItem*(a: DbArticle): ParsedItem =
  let body = if a.content.len > 0: a.content else: a.summary
  ParsedItem(guid: (if a.guid.len > 0: a.guid elif a.url.len > 0: a.url else: a.title), title: a.title,
             link: a.url, content: body, teaser: teaserOf(body), published: max(0'i64, a.publishedAt),
             itemType: detectType(a.title, a.url))

proc groupByFeed*(rows: seq[DbArticle]): OrderedTable[string, seq[ParsedItem]] =
  for row in rows:
    if row.title.len > 0: result.mgetOrPut(row.feedUrl, @[]).add row.toParsedItem()

proc toEntries*(feeds: Table[string, FeedRow]): seq[FeedEntry] =
  for url, f in feeds: result.add FeedEntry(url: url, name: f.fileName, enabled: true)

proc hostName(url: string): string =
  var h = url
  let p = h.find("://")
  if p >= 0: h = h[p + 3 .. ^1]
  h.split({'/', '?', ':'})[0]

proc newDaemonFeeds*(known: Table[string, FeedRow], list: seq[FeedEntry]): seq[FeedRow] =
  ## Enabled feeds the daemon holds and the feeds table lacks, filed under the folder "daemon".
  for e in list:
    if e.enabled and e.url notin known:
      result.add FeedRow(url: e.url, kind: "rss", folder: "daemon",
                         fileName: (if e.name.len > 0: e.name else: hostName(e.url)) & ".rss")
