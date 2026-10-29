import std/[os, times]
import unittest2
import feedcore/types
import store, ingest

proc item(guid, title: string, t = 1_700_000_000'i64): FeedItem =
  FeedItem(guid: guid, title: title, link: "https://x.example/" & guid, summary: "teaser", publishedTime: fromUnix(t))

proc count(db: PDb, where = "1"): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE " & where)
  defer: finalize(st)
  discard st.step()
  int(st.colInt(0))

suite "ingest":
  let path = getTempDir() / ("reader_ingest_" & $getCurrentProcessId() & ".db")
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

  test "ingested stories are searchable":
    check db.searchStories("three").len == 1

  test "prune removes old read stories only; unread and starred stay":
    db.exec("UPDATE story SET read = 1 WHERE title IN ('one', 'two')")
    db.exec("UPDATE story SET starred = 1 WHERE title = 'two'")
    # 'one' read+old, 'two' read+starred, 'three' unread+old
    check db.pruneStories(30, fromUnix(1_700_000_000 + 40 * 86400)) == 1
    check db.count("title = 'one'") == 0 and db.count("title IN ('two', 'three')") == 2
    check db.searchStories("one").len == 0
