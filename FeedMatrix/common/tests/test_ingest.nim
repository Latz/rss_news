import std/[os, times]
import unittest2
import feedcore/types
import store, ingest, queries

proc item(guid, title: string, t = 1_700_000_000'i64): FeedItem =
  FeedItem(guid: guid, title: title, link: "https://x.example/" & guid, summary: "teaser", publishedTime: fromUnix(t))

proc count(db: PDb, where = "1"): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE " & where)
  defer: finalize(st)
  discard st.step()
  int(st.colInt(0))

suite "ingest":
  let path = getTempDir() / ("feedmatrix_ingest_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  let url = "https://x.example/rss"
  let feed = db.addFeed(url)

  test "same items twice give no duplicates; only new ones are counted":
    let a = @[item("1", "one"), item("2", "two")]
    check db.ingestItems(feed, url, a) == 2
    check db.ingestItems(feed, url, a) == 0
    check db.ingestItems(feed, url, a & item("3", "three")) == 1
    check db.count() == 3

  test "fields: body beats summary, non-http links are dropped, undated gets now":
    var it = item("4", "four", 0)
    it.body = "full text"; it.link = "file:///etc/passwd"
    check db.ingestItems(feed, url, [it], fromUnix(1_800_000_000)) == 1
    let st = db.prepare("SELECT text, url, published FROM story WHERE title = 'four'")
    defer: finalize(st)
    check st.step()
    check st.colText(0) == "full text" and st.colText(1) == "" and st.colInt(2) == 1_800_000_000

  test "the feed's picture is kept, a non-http one dropped":
    var pic = item("p1", "with picture")
    pic.imageUrl = "https://cdn.example/p1.jpg"
    var bad = item("p2", "bad picture")
    bad.imageUrl = "javascript:alert(1)"
    check db.ingestItems(feed, url, [pic, bad]) == 2
    let st = db.prepare("SELECT title, image_url FROM story WHERE title IN ('with picture', 'bad picture') ORDER BY title")
    defer: finalize(st)
    check st.step() and st.colText(1) == ""
    check st.step() and st.colText(1) == "https://cdn.example/p1.jpg"

  test "a story stored without picture gets it when delivered again; a known picture stays, nothing counts as new":
    let plain = item("p3", "late picture")
    check db.ingestItems(feed, url, [plain]) == 1
    var again = plain
    again.imageUrl = "https://cdn.example/p3.jpg"
    check db.ingestItems(feed, url, [again]) == 0
    var other = plain
    other.imageUrl = "https://cdn.example/other.jpg"
    check db.ingestItems(feed, url, [other]) == 0
    let st = db.prepare("SELECT image_url FROM story WHERE title = 'late picture'")
    defer: finalize(st)
    check st.step() and st.colText(0) == "https://cdn.example/p3.jpg"

  test "the thumbnail variant is kept and filled in later too; storyThumbUrl prefers it, else the picture":
    var a = item("t1", "thumb at once")
    a.imageUrl = "https://cdn.example/t1.jpg"; a.thumbUrl = "https://cdn.example/t1-500.jpg"
    var b = item("t2", "thumb later")
    b.imageUrl = "https://cdn.example/t2.jpg"
    check db.ingestItems(feed, url, [a, b]) == 2
    b.thumbUrl = "https://cdn.example/t2-500.jpg"
    check db.ingestItems(feed, url, [b]) == 0
    let st = db.prepare("SELECT id, title FROM story WHERE title IN ('thumb at once', 'thumb later', 'with picture') ORDER BY title")
    defer: finalize(st)
    var thumbs: seq[string]
    while st.step(): thumbs.add db.storyThumbUrl(st.colInt(0))
    check thumbs == @["https://cdn.example/t1-500.jpg", "https://cdn.example/t2-500.jpg", "https://cdn.example/p1.jpg"]

  test "ingested stories are searchable":
    check db.searchStories("three").len == 1

  test "prune removes old read stories only; unread and starred stay":
    db.exec("UPDATE story SET read = 1 WHERE title IN ('one', 'two')")
    db.exec("UPDATE story SET starred = 1 WHERE title = 'two'")
    # 'one' read+old, 'two' read+starred, 'three' unread+old
    check db.pruneStories(30, fromUnix(1_700_000_000 + 40 * 86400)) == 1
    check db.count("title = 'one'") == 0 and db.count("title IN ('two', 'three')") == 2
    check db.searchStories("one").len == 0
