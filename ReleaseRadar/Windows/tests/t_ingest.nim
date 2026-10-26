import std/[unittest, os]
import store, ingest, feedsdb, feedbackend

suite "ingest":
  test "feeds.txt parsing":
    let feeds = parseFeedsFile("# c\n\nhttps://a/feed  My App\nhttps://b/feed\n")
    check feeds.len == 2
    check feeds[0] == ("https://a/feed", "My App")
    check feeds[1] == ("https://b/feed", "")

  test "feeds.txt sync adds only unknown feeds, creates the file":
    let dir = getTempDir() / "rr_test_feeds"
    removeDir(dir)
    let db = openStore(":memory:")
    check db.syncFeedsFile(feedsFilePath(dir)) == 18
    check db.syncFeedsFile(feedsFilePath(dir)) == 0
    removeDir(dir)

  test "daemon rows become apps and releases":
    let db = openStore(":memory:")
    let rows = @[
      DbArticle(rowid: 1, feedUrl: "https://g/releases.atom", feedTitle: "Release notes from g/app", title: "v1.0",
                url: "https://g/1", guid: "t1", content: "Fixes a crash", publishedAt: 100),
      DbArticle(rowid: 2, feedUrl: "https://g/releases.atom", feedTitle: "Release notes from g/app", title: "v1.1",
                url: "https://g/2", guid: "t2", summary: "CVE-2025-9", publishedAt: 200)]
    check db.ingestDaemonRows(rows) == 2
    check db.ingestDaemonRows(rows) == 0
    check db.listApps[0].name == "g/app"

  test "adoptDaemonFeeds adds new and disables dropped feeds":
    let db = openStore(":memory:")
    discard db.addApp("https://old", "old")
    check db.adoptDaemonFeeds(@[FeedEntry(url: "https://new", name: "new", enabled: true)])
    let apps = db.listApps
    check apps.len == 2
    for app in apps:
      check app.enabled == (app.url == "https://new")
    check not db.adoptDaemonFeeds(@[FeedEntry(url: "https://new", name: "new", enabled: true)])
