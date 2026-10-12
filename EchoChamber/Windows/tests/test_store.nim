import std/[os]
import unittest2
import ../src/echochamber/[store, model]

suite "store":
  test "insert dedups by url, loads and updates flags":
    let path = getTempDir() / "echochamber_test.db"
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
    var s = openStore(path)
    let p = Dot(id: articleId("https://a.example/1"), title: "T", url: "https://a.example/1", domain: "a.example",
                  teaser: "x", publishedAt: 1_700_000_000, x: -0.5, y: 0.25)
    check s.insertArticle(p, "body", 1_700_000_100)
    check not s.insertArticle(p, "body", 1_700_000_100)
    s.setRead(p.id, true)
    s.setBookmark(p.id, true)
    let pts = s.loadPoints(0)
    check pts.len == 1
    check pts[0].read and pts[0].bookmarked
    check abs(pts[0].x + 0.5) < 1e-6 and abs(pts[0].y - 0.25) < 1e-6
    check s.knownKeys() == @["https://a.example/1"]
    s.pruneOlderThan(2_000_000_000)   # bookmarked survives
    check s.loadPoints(0).len == 1
    s.close()
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"

suite "reading log":
  test "logs the first read only and survives pruning":
    let path = getTempDir() / "echochamber_test2.db"
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
    var s = openStore(path)
    let p = Dot(id: articleId("https://b.example/1"), title: "T", url: "https://b.example/1", domain: "b.example",
                publishedAt: 100, x: 0.4, y: 0.7)
    check s.insertArticle(p, "", 1000)
    s.logRead(p.id, 2000)
    s.logRead(p.id, 3000)               # second call must not add or move the entry
    s.logRead("missing", 3000)          # unknown article: nothing logged
    s.pruneOlderThan(10_000)            # article gone, log stays
    let reads = s.loadReads(0)
    check reads.len == 1
    check reads[0].readAt == 2000 and reads[0].domain == "b.example" and abs(reads[0].x - 0.4) < 1e-6
    check s.loadReads(2500).len == 0
    s.close()
    removeFile path; removeFile path & "-wal"; removeFile path & "-shm"
