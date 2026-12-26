## reader2's side of the feeddaemon link: rows of the daemon's feeds.db become stories through the same
## applyResults/ingest path as the own fetch (same guid_key, so a mode switch never duplicates a story).
## Which way fetches is decided by feedlink; nothing here knows the pipe.
import std/[os, tables, times, strutils, json]
import feedcore/types
import feedsdb, feedbackend, feedadapter, daemonclient
import feedremote
export feedremote.remoteCall, feedremote.checkRemote
import store/store, queries/queries, refresh/refresh

const DaemonAppId* = "reader2"

proc daemonDbPath*(workDir: string): string = workDir / "feeds.db"

proc toEntries*(db: PDb): seq[FeedEntry] =
  for f in db.feedInfos(): result.add FeedEntry(url: f.url, name: f.title, enabled: true)

proc adoptDaemonFeeds*(db: PDb, list: seq[FeedEntry]): bool =
  ## Enabled feeds the daemon holds and reader2 lacks are added at the top level. True if any was added.
  let before = db.feedInfos().len
  for entry in list:
    if entry.enabled: discard db.addFeed(entry.url, entry.name)
  db.feedInfos().len != before

proc toResults*(rows: openArray[DbArticle]): seq[FeedResult] =
  ## One ok FeedResult per feed, items in the shape feedcore's parser gives them.
  var at = initTable[string, int]()
  for row in rows:
    if row.url.len == 0 or row.title.len == 0: continue
    if row.feedUrl notin at:
      at[row.feedUrl] = result.len
      result.add FeedResult(url: row.feedUrl, ok: true)
    result[at[row.feedUrl]].items.add FeedItem(title: row.title, link: row.url, summary: row.summary, body: row.content,
      imageUrl: row.imageUrl, thumbUrl: row.thumbUrl, feedTitle: row.feedTitle, publishedTime: fromUnix(row.publishedAt), guid: row.guid,
      feedUrl: row.feedUrl, author: row.author)

proc storeArticles*(db: PDb, rows: openArray[DbArticle]): int =
  ## Stores daemon articles; rows of feeds reader2 does not hold are skipped. Returns how many were new.
  db.applyResults(toResults(rows)).newStories

proc mergeDaemonRows*(db: PDb, path: string, afterRowid: int64): tuple[added: int, lastRowid: int64] =
  ## Everything the local daemon delivered after `afterRowid` into its feeds.db, stored.
  let (rows, last) = drainDaemonRows(path, afterRowid)
  (db.storeArticles(rows), last)
