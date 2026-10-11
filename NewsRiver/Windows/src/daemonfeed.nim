## NewsRiver's side of the feeddaemon link: rows of the daemon's feeds.db become Articles with the same id (hash of
## the URL) the own parser gives, so a switch between the ways never duplicates, and the feed list travels both ways
## between config.json and the daemon. Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[os, strutils]
import feedsdb, feedbackend, feedadapter
import types, feeds, store

const DaemonAppId* = "newsriver"

proc daemonDbPath*(): string = dataDir() / "feeds.db"

proc toArticle*(row: DbArticle, feed: FeedCfg, now: int64): Article =
  ## `feed` is the configured feed of the row (publisher name and category come from it).
  result.title = truncate(row.title, 220)
  result.url = row.url
  result.teaser = truncate(if row.summary.len > 0: row.summary else: row.content, 280)
  if result.teaser.startsWith("Article URL:") or result.teaser == result.title: result.teaser = ""
  result.publishedAt = if row.publishedAt <= 0 or row.publishedAt > now: now else: row.publishedAt
  result.imageUrl = row.imageUrl
  result.domain = hostOf(row.url)
  result.id = fnv64(row.url)
  result.publisher = if feed.name.len > 0: feed.name elif row.feedTitle.len > 0: row.feedTitle else: result.domain
  result.feedUrl = row.feedUrl
  result.category = feed.category

proc toEntries*(feeds: seq[FeedCfg]): seq[FeedEntry] =
  for f in feeds: result.add FeedEntry(url: f.url, name: f.name, enabled: true)

proc adoptDaemonFeeds*(feeds: var seq[FeedCfg], list: seq[FeedEntry]): bool =
  ## Enabled feeds the daemon holds and config.json lacks are appended (no column of their own: the "all feeds"
  ## columns show them). True if the list grew.
  for e in list:
    if not e.enabled: continue
    var known = false
    for f in feeds:
      if f.url == e.url: known = true
    if not known:
      feeds.add FeedCfg(url: e.url, name: e.name)
      result = true
