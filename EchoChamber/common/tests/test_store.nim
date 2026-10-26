import std/[os]
import unittest2
import ../src/[store, model]

suite "store":
  test "insert dedups by url, loads and updates flags":
    let path = getTempDir() / "echochamber_test.db"
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
    var store = openStore(path)
    let dot = Dot(id: articleId("https://a.example/1"), title: "T", url: "https://a.example/1", domain: "a.example",
                  teaser: "x", publishedAt: 1_700_000_000, x: -0.5, y: 0.25)
    check store.insertArticle(dot, "body", 1_700_000_100)
    check not store.insertArticle(dot, "body", 1_700_000_100)
    store.setRead(dot.id, true)
    store.setBookmark(dot.id, true)
    let pts = store.loadPoints(0)
    check pts.len == 1
    check pts[0].read and pts[0].bookmarked
    check abs(pts[0].x + 0.5) < 1e-6 and abs(pts[0].y - 0.25) < 1e-6
    check store.knownKeys() == @["https://a.example/1"]
    store.pruneOlderThan(2_000_000_000)   # bookmarked survives
    check store.loadPoints(0).len == 1
    store.close()
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"

suite "reading log":
  test "logs the first read only and survives pruning":
    let path = getTempDir() / "echochamber_test2.db"
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
    var store = openStore(path)
    let dot = Dot(id: articleId("https://b.example/1"), title: "T", url: "https://b.example/1", domain: "b.example",
                publishedAt: 100, x: 0.4, y: 0.7)
    check store.insertArticle(dot, "", 1000)
    store.logRead(dot.id, 2000)
    store.logRead(dot.id, 3000)               # second call must not add or move the entry
    store.logRead("missing", 3000)          # unknown article: nothing logged
    store.pruneOlderThan(10_000)            # article gone, log stays
    let reads = store.loadReads(0)
    check reads.len == 1
    check reads[0].readAt == 2000 and reads[0].domain == "b.example" and abs(reads[0].x - 0.4) < 1e-6
    check store.loadReads(2500).len == 0
    store.close()
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
