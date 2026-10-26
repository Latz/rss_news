## DevFeed's side of the feeddaemon link: rows of the daemon's feeds.db go through the same storeItems step the own
## fetch uses (same guid dedupe, same ids, FTS index and item types), and the feed list travels both ways between
## the `feeds` table and the daemon. Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[os, tables, strutils]
import feedsdb, feedbackend, feedadapter
import store/db, net/feedparse

const DaemonAppId* = "devfeed"

proc daemonWorkDir*(): string = defaultDbPath().parentDir
proc daemonDbPath*(): string = daemonWorkDir() / "feeds.db"

proc toParsedItem*(article: DbArticle): ParsedItem =
  let body = if article.content.len > 0: article.content else: article.summary
  ParsedItem(guid: (if article.guid.len > 0: article.guid elif article.url.len > 0: article.url else: article.title), title: article.title,
             link: article.url, content: body, teaser: teaserOf(body), published: max(0'i64, article.publishedAt),
             itemType: detectType(article.title, article.url))

proc groupByFeed*(rows: seq[DbArticle]): OrderedTable[string, seq[ParsedItem]] =
  for row in rows:
    if row.title.len > 0: result.mgetOrPut(row.feedUrl, @[]).add row.toParsedItem()

proc toEntries*(feeds: Table[string, FeedRow]): seq[FeedEntry] =
  for url, feed in feeds: result.add FeedEntry(url: url, name: feed.fileName, enabled: true)

proc hostName(url: string): string =
  var h = url
  let schemeEnd = h.find("://")
  if schemeEnd >= 0: h = h[schemeEnd + 3 .. ^1]
  h.split({'/', '?', ':'})[0]

proc newDaemonFeeds*(known: Table[string, FeedRow], list: seq[FeedEntry]): seq[FeedRow] =
  ## Enabled feeds the daemon holds and the feeds table lacks, filed under the folder "daemon".
  for entry in list:
    if entry.enabled and entry.url notin known:
      result.add FeedRow(url: entry.url, kind: "rss", folder: "daemon",
                         fileName: (if entry.name.len > 0: entry.name else: hostName(entry.url)) & ".rss")
