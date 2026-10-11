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

proc toFeedItem*(a: DbArticle): core.FeedItem =
  core.FeedItem(title: a.title, link: a.url, summary: a.summary, body: a.content, imageUrl: a.imageUrl,
                feedTitle: a.feedTitle, published: a.publishedRfc822, publishedTime: fromUnix(a.publishedAt),
                guid: a.guid, feedUrl: a.feedUrl)

proc readDaemonRows*(afterRowid: int64, path = daemonDbPath()): tuple[rows: seq[DbArticle], lastRowid: int64] =
  drainDaemonRows(path, afterRowid)

proc toEntries*(feeds: seq[Feed]): seq[FeedEntry] =
  for f in feeds: result.add FeedEntry(url: f.url, name: f.name, enabled: true)

proc newDaemonFeeds*(feeds: seq[Feed], list: seq[FeedEntry]): seq[Feed] =
  ## Enabled feeds the daemon holds and feeds.txt lacks.
  for e in list:
    if not e.enabled: continue
    var known = false
    for f in feeds:
      if f.url == e.url: known = true
    if not known:
      result.add Feed(name: (if e.name.len > 0: e.name else: e.url), url: e.url)
