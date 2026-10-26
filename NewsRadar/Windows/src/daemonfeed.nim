## NewsRadar's side of the feeddaemon link: rows of the daemon's feeds.db become feedcore FeedItems for the same
## toArticles step the own fetch uses (so category, importance and location come out the same), and feeds.txt
## travels both ways with the daemon's list. Which way fetches is decided by feedlink; nothing here talks to the
## pipe. The daemon does not carry GeoRSS points, so in daemon mode every location comes from the rule-based parser.
import std/[times, os, strutils]
import feedsdb, feedbackend, feedadapter
import feedcore/types as core
import geo, store

const DaemonAppId* = "newsradar"

proc daemonDbPath*(): string = dataDir() / "feeds.db"

proc toFeedItem*(article: DbArticle): core.FeedItem =
  core.FeedItem(title: article.title, link: article.url, summary: article.summary, body: article.content, imageUrl: article.imageUrl,
                feedTitle: article.feedTitle, published: article.publishedRfc822, publishedTime: fromUnix(article.publishedAt),
                guid: article.guid, feedUrl: article.feedUrl)

proc readDaemonRows*(afterRowid: int64, path = daemonDbPath()): tuple[rows: seq[DbArticle], lastRowid: int64] =
  drainDaemonRows(path, afterRowid)

proc toEntries*(feeds: seq[Feed]): seq[FeedEntry] =
  for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: true)

proc newDaemonFeeds*(feeds: seq[Feed], list: seq[FeedEntry]): seq[Feed] =
  ## Enabled feeds the daemon holds and feeds.txt lacks.
  for entry in list:
    if not entry.enabled: continue
    var known = false
    for feed in feeds:
      if feed.url == entry.url: known = true
    if not known:
      result.add Feed(name: (if entry.name.len > 0: entry.name else: entry.url), url: entry.url)
