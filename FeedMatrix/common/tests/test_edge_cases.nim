## Odd input at the trust boundaries: OPML from other programs, feed items from the web, search lines typed by the user.
import std/[os, strutils, times, monotimes]
import unittest2
import feedcore/types
import store, queries, opml, ingest

proc tempDb(name: string): (PDb, string) =
  let path = getTempDir() / ("feedmatrix_edge_" & name & "_" & $getCurrentProcessId() & ".db")
  (openStore(path), path)

proc cleanup(path: string) =
  for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

proc urls(entries: seq[OpmlEntry]): seq[string] =
  for e in entries:
    if e.url.len > 0: result.add e.url

suite "opml: odd input":
  test "nothing to import":
    check parseOpml("").len == 0
    check parseOpml("   \r\n\t ").len == 0
    check parseOpml("not xml at all").len == 0
    check parseOpml("<opml><body></body></opml>").len == 0

  test "truncated files do not raise or loop":
    check parseOpml("<opml><body><outline text=\"x\" xmlUrl=\"https://a.example/r").len == 0   # no closing '>'
    check parseOpml("<opml><!-- never closed <outline xmlUrl=\"https://a.example/r\"/>").len == 0
    check parseOpml("<opml><body><outline text=\"a\"><outline xmlUrl=\"https://a.example/r\"/>").urls == @["https://a.example/r"]
    check parseOpml("<").len == 0 and parseOpml(">").len == 0 and parseOpml("<<<<>>>>").len == 0

  test "more closing tags than opening ones":
    check parseOpml("</outline></outline><outline text=\"a\" xmlUrl=\"https://a.example/r\"/></outline></outline>").urls ==
          @["https://a.example/r"]

  test "only outline tags count, and only whole attribute names":
    check parseOpml("<outlines xmlUrl=\"https://a.example/r\"/>").len == 0
    check parseOpml("<outline data-xmlUrl=\"https://a.example/r\"/>").len == 0
    check parseOpml("<outline xmlUrlx=\"https://a.example/r\"/>").len == 0
    check parseOpml("<outline htmlUrl=\"https://a.example/site\"/>").len == 0        # a web page is not a feed
    check parseOpml("<outline text='a' xmlUrl = 'https://a.example/r' />").urls == @["https://a.example/r"]
    check parseOpml("<outline\n  text=\"a\"\n  xmlUrl=\"https://a.example/r\"\n/>").urls == @["https://a.example/r"]

  test "addresses that are not http(s) are dropped, case of the scheme does not matter":
    let xml = "<outline xmlUrl=\"ftp://a.example/r\"/><outline xmlUrl=\"javascript:alert(1)\"/><outline xmlUrl=\"example.com/rss\"/>" &
              "<outline xmlUrl=\"//cdn.example/r\"/><outline xmlUrl=\"HTTPS://UP.example/r\"/><outline xmlUrl=\"  https://sp.example/r  \"/>"
    check parseOpml(xml).urls == @["HTTPS://UP.example/r", "https://sp.example/r"]

  test "names: text, then title, folders without a name":
    let entries = parseOpml("<outline title=\"Only Title\" xmlUrl=\"https://a.example/r\"/><outline><outline xmlUrl=\"https://b.example/r\"/></outline>")
    check entries[0].title == "Only Title"
    check entries[1].folders == @["?"]
    check parseOpml("<outline text=\"  padded  \" xmlUrl=\"https://a.example/r\"/>")[0].title == "padded"

  test "entities that are broken or out of range stay as they are":
    let t = proc (name: string): string =
      parseOpml("<outline text=\"" & name & "\" xmlUrl=\"https://a.example/r\"/>")[0].title
    check t("a &amp; b") == "a & b"
    check t("a &amp b") == "a &amp b"                  # no ';'
    check t("&bogus;") == "&bogus;"
    check t("&#0;") == "&#0;" and t("&#x110000;") == "&#x110000;" and t("&#xZZ;") == "&#xZZ;"
    check t("&#128512;") == "\xF0\x9F\x98\x80"           # 4-byte code point
    check t("&;") == "&;" and t("&") == "&"

  test "importing the same feed twice in one file counts it once":
    let (db, path) = tempDb("dup")
    defer: close(db); cleanup(path)
    let r = db.importOpml("<outline text=\"a\" xmlUrl=\"https://a.example/r\"/><outline text=\"a\" xmlUrl=\"https://a.example/r\"/>")
    check r.feeds == 1 and r.skipped == 1

  test "a known feed without a folder moves into the folder of a later import, one with a folder stays":
    let (db, path) = tempDb("move")
    defer: close(db); cleanup(path)
    discard db.importOpml("<outline text=\"a\" xmlUrl=\"https://a.example/r\"/><outline text=\"F\"><outline text=\"b\" xmlUrl=\"https://b.example/r\"/></outline>")
    discard db.importOpml("<outline text=\"G\"><outline text=\"a\" xmlUrl=\"https://a.example/r\"/><outline text=\"b\" xmlUrl=\"https://b.example/r\"/></outline>")
    let st = db.prepare("SELECT f.url, d.name FROM feed f JOIN folder d ON d.id = f.folder_id ORDER BY f.url")
    defer: finalize(st)
    check st.step() and st.colText(1) == "G"             # a had none: moved
    check st.step() and st.colText(1) == "F"             # b was in F: stays

  test "5000 feeds in 50 folders import in one go":
    let (db, path) = tempDb("big")
    defer: close(db); cleanup(path)
    var xml = "<opml><body>"
    for folder in 1 .. 50:
      xml.add "<outline text=\"folder " & $folder & "\">"
      for i in 1 .. 100:
        xml.add "<outline text=\"feed " & $i & "\" xmlUrl=\"https://f" & $folder & "-" & $i & ".example/rss\"/>"
      xml.add "</outline>"
    xml.add "</body></opml>"
    let t = getMonoTime()
    let r = db.importOpml(xml)
    check r.feeds == 5000 and r.folders == 50 and r.skipped == 0
    check (getMonoTime() - t).inMilliseconds < 5000
    check db.feedInfos().len == 5000

suite "ingest: odd feed items":
  let (db, path) = tempDb("ingest")
  defer: close(db); cleanup(path)
  let url = "https://x.example/rss"
  let feed = db.addFeed(url)

  test "an empty list is a no-op":
    check db.ingestItems(feed, url, newSeq[FeedItem]()) == 0

  test "items without guid, link or title are still stored once":
    let bare = FeedItem(summary: "just text")
    check db.ingestItems(feed, url, [bare]) == 1
    check db.ingestItems(feed, url, [bare]) == 0

  test "an item without a title is named by its published date, else by the fetch date":
    let feed2 = db.addFeed("https://t.example/rss")
    let pub = fromUnix(1_700_000_000)
    let now = fromUnix(1_800_000_000)
    check db.ingestItems(feed2, "https://t.example/rss", [FeedItem(guid: "a", title: "  ", publishedTime: pub),
                                                          FeedItem(guid: "b", summary: "x")], now) == 2
    var titles: seq[string]
    for story in db.stories(feedId = feed2): titles.add story.title
    check pub.local.format("yyyy-MM-dd HH:mm") in titles and now.local.format("yyyy-MM-dd HH:mm") in titles

  test "the same guid in two feeds gives two stories":
    let other = db.addFeed("https://y.example/rss")
    let it = FeedItem(guid: "same", title: "shared", link: "https://z.example/1")
    check db.ingestItems(feed, url, [it]) == 1
    check db.ingestItems(other, "https://y.example/rss", [it]) == 1

  test "huge and odd text is stored whole and found again":
    let long = "word ".repeat(40_000)                       # 200 kB
    let it = FeedItem(guid: "long", title: "Längster \U0001F600 Titel", summary: long, link: "https://x.example/long")
    check db.ingestItems(feed, url, [it]) == 1
    let body = db.storyBody(db.stories(feedId = feed)[0].id)
    check db.stories(feedId = feed).len >= 1
    check db.searchStories("längster").len == 1
    var found = false
    for s in db.stories(feedId = feed):
      if s.title.startsWith("Längster"): found = db.storyBody(s.id).text.len == long.len
    check found
    discard body

  test "quotes and semicolons in text do not break the statement":
    let it = FeedItem(guid: "q", title: "Robert'); DROP TABLE story;--", link: "https://x.example/q", summary: "\"quoted\" 'single'")
    check db.ingestItems(feed, url, [it]) == 1
    check db.stories(feedId = feed).len >= 1
    check db.searchStories("drop table").len == 1

  test "5000 items in one call":
    var items: seq[FeedItem]
    for i in 1 .. 5000: items.add FeedItem(guid: "bulk" & $i, title: "bulk " & $i, link: "https://x.example/b" & $i)
    let t = getMonoTime()
    check db.ingestItems(feed, url, items) == 5000
    check (getMonoTime() - t).inMilliseconds < 5000
    check db.ingestItems(feed, url, items) == 0

  test "retention keeps unread and starred stories":
    let old = FeedItem(guid: "ancient", title: "ancient", link: "https://x.example/a", publishedTime: fromUnix(1_000_000))
    discard db.ingestItems(feed, url, [old])
    var id = 0'i64
    for s in db.stories(feedId = feed, limit = 100000):
      if s.title == "ancient": id = s.id
    check db.pruneStories(30) == 0                            # unread: stays
    db.setRead(id)
    db.toggleStar(id)
    check db.pruneStories(30) == 0                            # read but starred: stays
    db.toggleStar(id)
    db.setLater(id, 5)
    check db.pruneStories(30) == 0                            # read but read later: stays
    db.setLater(id, 0)
    check db.pruneStories(30) >= 1                            # read, unstarred, old: goes

suite "search: odd lines":
  let (db, path) = tempDb("search")
  defer: close(db); cleanup(path)
  let feed = db.addFeed("https://s.example/rss")
  for (title, text) in [("Grüne Äpfel", "ernte"), ("c++ and C#", "code"), ("emoji \U0001F600 fun", "smile"),
                        ("NEAR AND OR NOT", "operators"), ("title: colon", "colon")]:
    db.exec("INSERT INTO story (feed_id, guid_key, title, text) VALUES (" & $feed & ", '" & title.replace("'", "''") & "', '" &
            title.replace("'", "''") & "', '" & text & "')")

  test "FTS syntax typed by the user is searched as words, never as syntax":
    for line in ["AND", "OR", "NOT", "NEAR", "NEAR/2", "title:", "title: colon", "(", ")", "*", "**", "^", "-", "+", "\"", "\"\"", "'",
                 "a AND", "x OR (", "col:umn:x", "\\", ";", "--", "%", "_"]:
      discard db.searchStories(line)                          # must not raise
    check db.searchStories("title: colon").len == 1
    check db.searchStories("NEAR AND OR NOT").len == 1

  test "blank lines find nothing":
    check db.searchStories("").len == 0 and db.searchStories("   ").len == 0 and db.searchStories("\t\n").len == 0

  test "umlauts fold, prefixes match, limits hold":
    check db.searchStories("apfel").len == 1 and db.searchStories("äpfel").len == 1 and db.searchStories("gru").len == 1
    check db.searchStories("e", limit = 2).len <= 2
    check db.searchStories("emoji", limit = 0).len == 0

  test "a very long line does not raise":
    discard db.searchStories("word ".repeat(5000))
    discard db.searchStories("x".repeat(100_000))
