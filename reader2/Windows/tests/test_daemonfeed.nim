import std/[os, times]
import unittest2
import feedcore/types
import feedsdb, feedbackend
import store, refresh, daemonfeed

suite "daemonfeed":
  let path = getTempDir() / ("reader2_daemon_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  discard db.addFeed("https://a.example/rss")
  let rows = @[
    DbArticle(rowid: 1, feedUrl: "https://a.example/rss", feedTitle: "A", title: "one", url: "https://a.example/1", guid: "g1", publishedAt: 100),
    DbArticle(rowid: 2, feedUrl: "https://a.example/rss", title: "two", url: "https://a.example/2", publishedAt: 200),
    DbArticle(rowid: 3, feedUrl: "https://unknown.example/rss", title: "x", url: "https://unknown.example/x"),
    DbArticle(rowid: 4, feedUrl: "https://a.example/rss", title: "", url: "https://a.example/empty")]

  test "rows grouped per feed, empty ones dropped":
    let res = toResults(rows)
    check res.len == 2 and res[0].items.len == 2 and res[0].items[0].guid == "g1"

  test "stored once, unknown feeds skipped, same key as the own fetch":
    check db.applyResults(toResults(rows)).newStories == 2
    check db.applyResults(toResults(rows)).newStories == 0
    let own = FeedResult(url: "https://a.example/rss", ok: true, items: @[FeedItem(title: "one", link: "https://a.example/1",
                         guid: "g1", publishedTime: fromUnix(100))])
    check db.applyResults([own]).newStories == 0

  test "daemon-only feeds are added":
    check db.adoptDaemonFeeds(@[FeedEntry(url: "https://b.example/rss", name: "B", enabled: true)])
    check not db.adoptDaemonFeeds(@[FeedEntry(url: "https://b.example/rss", name: "B", enabled: true)])
