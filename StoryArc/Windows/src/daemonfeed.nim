## StoryArc's side of the feeddaemon link: rows of the daemon's feeds.db become Articles, the feed list is shared
## with the daemon by index (Article.feed points into feedUrls). The fetching itself (daemon or own) is chosen by
## feedlink; nothing here knows the pipe.
import std/[sets, hashes, os]
import feedsdb, feedbackend, feedadapter
import model, store

const DaemonAppId* = "storyarc"

proc daemonDbPath*(): string = appDir() / "feeds.db"

proc feedIndex*(feedUrls: var seq[string], url: string): int16 =
  ## Index into feedUrls; a feed only the daemon knows is appended, so stored indices stay valid.
  for i, u in feedUrls:
    if u == url: return int16(i)
  feedUrls.add url
  int16(feedUrls.high)

proc toEntries*(feedUrls: seq[string]): seq[FeedEntry] =
  for u in feedUrls: result.add FeedEntry(url: u, name: "", enabled: true)

proc adoptDaemonFeeds*(feedUrls: var seq[string], list: seq[FeedEntry]): bool =
  ## Enabled feeds the daemon holds and StoryArc lacks are appended. True if the list grew.
  let before = feedUrls.len
  for e in list:
    if e.enabled: discard feedIndex(feedUrls, e.url)
  feedUrls.len != before

proc toArticle*(row: DbArticle, feedUrls: var seq[string]): Article =
  Article(ts: if row.publishedAt > 0: row.publishedAt else: row.fetchedAt, feed: feedIndex(feedUrls, row.feedUrl),
          link: row.url, title: row.title, snippet: row.summary, parent: -1)

proc mergeDaemonRows*(path: string, afterRowid: int64, arts: var seq[Article], seen: var HashSet[Hash],
                      feedUrls: var seq[string]): tuple[added: int, lastRowid: int64] =
  ## Everything the daemon delivered after `afterRowid`, added to `arts` unless its link is already known.
  let (rows, last) = drainDaemonRows(path, afterRowid)
  result.lastRowid = last
  for row in rows:
    if row.url.len == 0 or row.title.len == 0: continue
    let a = toArticle(row, feedUrls)
    if not seen.containsOrIncl(hash(a.link)):
      arts.add a
      inc result.added
