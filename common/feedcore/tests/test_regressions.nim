## Regression tests for the issues found in the feedcore code review.

import unittest2
import std/[tables, sets, os, times, monotimes, strutils]
import feedcore/[types, fetcher, feedbody, htmlsanitize, charset, compression,
                 fetchschedule, identity, statestore, atomicwrite, parser]
import zippy
import testserver

let port = startServer()
let base = "http://127.0.0.1:" & $port

proc policy(): FetchPolicy =
  FetchPolicy(timeoutSec: 5, maxItemsPerFeed: 10, maxAgeSeconds: 0, bypassSchedule: true,
              bypassDisabled: true, notFoundThreshold: 3, baseIntervalSec: 900,
              userAgent: "Reg/1.0", proxy: "", maxWorkers: 2)

proc fetchAll(urls: seq[string]): Table[string, FeedResult] =
  check fetchAllAsync(urls, initTable[string, FeedState](), initHashSet[string](), policy())
  let until = getMonoTime() + initDuration(seconds = 15)
  while getMonoTime() < until:
    let r = pollResults()
    if r.ready:
      for fr in r.results: result[fr.url] = fr
      return
    sleep(20)
  fail()

proc rss(items: string): string =
  "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\" " &
  "xmlns:georss=\"http://www.georss.org/georss\"><channel><title>T</title><link>http://x/</link>" &
  "<description>d</description>" & items & "</channel></rss>"

const AtomHead = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>i</id><title>t</title><updated>2024-01-01T00:00:00Z</updated>"

suite "error backoff (overflow after long outages)":
  test "a feed down for months never gets a negative or shrinking backoff":
    var state = defaultFeedState()
    var last = 0
    for errors in [1, 10, 40, 60, 100, 2000, 100_000]:
      state.consecutiveErrorCount = errors
      let delay = computeErrorBackoffSec(state, 900)
      check delay >= 900
      check delay <= MaxErrorBackoffSec
      check delay >= last
      last = delay

  test "a per-feed interval above the cap is not retried sooner after an error":
    var state = defaultFeedState()
    state.consecutiveErrorCount = 3
    check computeErrorBackoffSec(state, 12 * 3600) == 12 * 3600

  test "loading clamps absurd counters from a hand-edited state file":
    let path = getTempDir() / "feedcore_reg_state.json"
    writeFile(path, """{"http://a/": {"consecutiveErrorCount": 999999999, "consecutive404Count": -5,
                                       "consecutiveNoChangeCount": -1}}""")
    let states = loadFeedStates(path)
    removeFile(path)
    check states["http://a/"].consecutiveErrorCount <= 10_000
    check states["http://a/"].consecutive404Count == 0
    check states["http://a/"].consecutiveNoChangeCount == 0

suite "fetch: validators and statuses":
  test "the ETag of a body that failed to parse is not remembered":
    let url = base & "/badetag.xml"
    let r = fetchAll(@[url])[url]
    check not r.ok
    check r.newState.etag == ""

  test "403 backs off like an error instead of retrying at the base rate":
    let url = base & "/403"
    let r = fetchAll(@[url])[url]
    check not r.ok
    check r.newState.consecutiveErrorCount == 1
    check r.newState.nextEligibleCheck - r.newState.lastCheckedAt >= initDuration(seconds = 1800)

suite "feed parsing":
  test "CDATA-wrapped pubDate is read":
    let r = parseFeed(rss("<item><title>a</title><link>http://x/a</link>" &
                          "<pubDate><![CDATA[Mon, 01 Jan 2024 12:00:00 GMT]]></pubDate></item>"))
    check r.ok
    check r.items[0].published == "Mon, 01 Jan 2024 12:00:00 GMT"
    check r.items[0].publishedTime.toUnix() == 1704110400

  test "CDATA-wrapped Atom updated and dc:date are read":
    let atom = AtomHead & "<entry><id>1</id><title>e</title><link href=\"http://x/e\"/>" &
               "<updated><![CDATA[2024-01-01T12:00:00Z]]></updated></entry></feed>"
    check parseFeed(atom).items[0].publishedTime.toUnix() == 1704110400
    let dc = rss("<item><title>a</title><dc:date><![CDATA[2024-01-01T12:00:00Z]]></dc:date></item>")
    check parseFeed(dc).items[0].publishedTime.toUnix() == 1704110400

  test "Atom entry link prefers rel=alternate over self/enclosure":
    let atom = AtomHead & "<entry><id>1</id><title>e</title><updated>2024-01-01T12:00:00Z</updated>" &
               "<link rel=\"self\" href=\"http://x/self\"/>" &
               "<link rel=\"enclosure\" type=\"audio/mpeg\" href=\"http://x/a.mp3\"/>" &
               "<link rel=\"alternate\" href=\"http://x/article\"/></entry></feed>"
    check parseFeed(atom).items[0].link == "http://x/article"

  test "Atom entry with only a rel-less link uses it":
    let atom = AtomHead & "<entry><id>1</id><title>e</title><updated>2024-01-01T12:00:00Z</updated>" &
               "<link href=\"http://x/plain\"/></entry></feed>"
    check parseFeed(atom).items[0].link == "http://x/plain"

  test "a bare & inside CDATA is left alone (link and guid)":
    let r = parseFeed(rss("<item><title>a</title><link><![CDATA[http://x/?a=1&b=2]]></link>" &
                          "<guid><![CDATA[g?x=1&y=2]]></guid></item>"))
    check r.items[0].link == "http://x/?a=1&b=2"
    check r.items[0].guid == "g?x=1&y=2"

  test "a bare & outside CDATA is still repaired, also after a CDATA section":
    let r = parseFeed(rss("<item><title>Tom & Jerry</title><link><![CDATA[http://x/]]></link>" &
                          "<description>A & B</description></item>"))
    check r.ok
    check r.items[0].title == "Tom & Jerry"
    check r.items[0].summary == "A & B"

  test "items without a date survive maxAgeSecs":
    let r = parseFeed(rss("<item><title>undated</title><link>http://x/u</link></item>" &
                          "<item><title>old</title><link>http://x/o</link>" &
                          "<pubDate>Mon, 01 Jan 2001 12:00:00 GMT</pubDate></item>"),
                      maxAgeSecs = 3600)
    check r.ok
    check r.items.len == 1
    check r.items[0].title == "undated"

  test "NaN / inf coordinates are not accepted":
    check not parseFeed(rss("<item><title>a</title><georss:point>nan nan</georss:point></item>")).items[0].hasGeo
    check not parseFeed(rss("<item><title>a</title><georss:point>inf 10</georss:point></item>")).items[0].hasGeo
    check parseFeed(rss("<item><title>a</title><georss:point>50.5 10.5</georss:point></item>")).items[0].hasGeo

  test "dates keep parsing when the format changes between items":
    check parsePublished("Mon, 01 Jan 2024 12:00:00 GMT").toUnix() == 1704110400
    check parsePublished("2024-01-01T12:00:00Z").toUnix() == 1704110400
    check parsePublished("Mon, 01 Jan 2024 12:00:00 GMT").toUnix() == 1704110400
    check parsePublished("garbage").toUnix() == 0

suite "plain-text sanitising":
  test "block tags separate words":
    check sanitizeToPlainText("Hello<br>World") == "Hello World"
    check sanitizeToPlainText("<p>one</p><p>two</p>") == "one two"
    check sanitizeToPlainText("<ul><li>a</li><li>b</li></ul>") == "a b"

  test "inline tags do not split a word":
    check sanitizeToPlainText("<b>Hel</b>lo") == "Hello"

  test "a < that starts no tag is text":
    check sanitizeToPlainText("a < b and c > d") == "a < b and c > d"
    check sanitizeToPlainText("x <3 y") == "x <3 y"

  test "named entities common in German feeds are decoded":
    check sanitizeToPlainText("Gr&uuml;&szlig;e &ndash; M&auml;rz&hellip;") == "Grüße – März…"
    check sanitizeToPlainText("&bdquo;Zitat&ldquo; &euro;5") == "„Zitat“ €5"
    check sanitizeToPlainText("&unknownentity; stays") == "&unknownentity; stays"

  test "a named entity in a feed title reaches the item decoded":
    let r = parseFeed(rss("<item><title>Gr&uuml;n</title><link>http://x/g</link></item>"))
    check r.items[0].title == "Grün"

  test "many script blocks are handled":
    var html = ""
    for i in 0 ..< 2000: html.add("<script>x</script>t")
    check sanitizeToPlainText(html).len == 2000

  test "firstImageSrc ignores data-src and takes the src attribute":
    check firstImageSrc("""<img data-src="http://x/lazy.jpg" src="http://x/real.jpg">""") == "http://x/real.jpg"
    check firstImageSrc("""<img src="http://x/a.jpg">""") == "http://x/a.jpg"

suite "charset":
  test "a UTF-16 BOM decides the byte order over a bare utf-16 label":
    # "ä" as UTF-16BE with BOM, labelled plain "utf-16" (which means LE here)
    check transcodeToUtf8("\xFE\xFF\x00\xE4", "utf-16").endsWith("ä")

  test "iso-8859-15 and windows-125x are converted":
    check transcodeToUtf8("\xE4", "windows-1252") == "ä"
    check transcodeToUtf8("\xE4", "iso-8859-15") == "ä"
    check transcodeToUtf8("\xA4", "iso-8859-15") == "€"

suite "compression":
  test "a gzip body declaring a huge size is refused, not allocated":
    var bomb = compress("hello world, hello world", dataFormat = dfGzip)
    for offset in 1 .. 4: bomb[bomb.len - offset] = '\xFF'   # forge ISIZE to ~4 GB
    check decompressBody(bomb, "gzip") == bomb

  test "a normal gzip body still decompresses":
    check decompressBody(compress("hello", dataFormat = dfGzip), "gzip") == "hello"

suite "identity":
  test "the fallback key is a fixed, input-dependent value":
    let key = contentKey("http://f/", "", "", "title", "summary")
    check key == contentKey("http://f/", "", "", "title", "summary")
    check key != contentKey("http://f/", "", "", "title", "other")
    check key.split('#')[^1].len == 16

  test "the hash value is pinned (it is persisted in the seen file)":
    check contentKey("f", "", "", "", "") == "f#AF63C74C8601C8DD"   # FNV-1a of "\n"

suite "atomic write":
  test "repeated writes leave the last content and no temp files":
    let dir = getTempDir() / "feedcore_reg_atomic"
    createDir(dir)
    let path = dir / "f.json"
    for i in 0 ..< 20: writeFileAtomic(path, $i)
    check readFile(path) == "19"
    var leftovers = 0
    for f in walkFiles(dir / "*.tmp"): inc leftovers
    check leftovers == 0
    removeDir(dir)

  test "a failed write raises and removes its temp file":
    let dir = getTempDir() / "feedcore_reg_atomic2"
    createDir(dir)
    createDir(dir / "target")   # a directory where the file should go: the rename fails
    expect CatchableError:
      writeFileAtomic(dir / "target", "x")
    var leftovers = 0
    for f in walkFiles(dir / "*.tmp"): inc leftovers
    check leftovers == 0
    removeDir(dir)

suite "non-feed responses (dead feed URLs)":
  const htmlPage = "<!DOCTYPE html><html><head><title>Blog</title>" &
    "<link rel=\"alternate\" type=\"application/rss+xml\" title=\"Blog\" href=\"/feed.xml\">" &
    "<link rel=\"stylesheet\" href=\"s.css\"></head><body><p>Hello</p></body></html>"

  test "an HTML page is named as such, not reported as a XML syntax error":
    let r = parseFeedBody("<!doctype html><html><head><meta charset=utf-8></head><body></body></html>", 10, 0)
    check not r.ok
    check r.error == "not a feed: HTML page"

  test "the feed an HTML page advertises is named":
    check parseFeedBody(htmlPage, 10, 0).error == "not a feed: HTML page (advertises feed: /feed.xml)"
    check findFeedLink(htmlPage) == "/feed.xml"

  test "autodiscovery takes atom links and ignores non-feed alternates":
    check findFeedLink("""<link rel="alternate" type="text/html" href="/de/"><link rel='alternate' type='application/atom+xml' href='https://x/atom'>""") ==
          "https://x/atom"
    check findFeedLink("<link rel=\"stylesheet\" href=\"s.css\">") == ""
    check findFeedLink("<link rel=\"alternate\" type=\"application/rss+xml\"") == ""

  test "HTML with a BOM and leading whitespace, and without a doctype, is recognised":
    check parseFeedBody("\xEF\xBB\xBF  \n<HTML><BODY>x</BODY></HTML>", 10, 0).error == "not a feed: HTML page"

  test "JSON and empty responses get their own reason":
    check parseFeedBody("""{"id": 49349, "date": "2015-03-21", "guid": {"rendered": "x"}}""", 10, 0).error.startsWith("not a feed: JSON")
    check parseFeedBody("[1,2]", 10, 0).error.startsWith("not a feed: JSON")
    check parseFeedBody("", 10, 0).error == "empty response"
    check parseFeedBody(" \r\n\t ", 10, 0).error == "empty response"

  test "real feeds are not mistaken for HTML (markup in descriptions, XHTML content)":
    let withHtml = rss("<item><title>a</title><link>http://x/a</link><description><![CDATA[<html><body>x</body></html>]]></description></item>")
    check parseFeedBody(withHtml, 10, 0).ok
    check parseFeedBody("<?xml version=\"1.0\"?><!-- <html> --><rss version=\"2.0\"><channel><title>t</title><link>l</link><description>d</description></channel></rss>", 10, 0).ok
    check notAFeedReason("<?xml version=\"1.0\"?><feed xmlns=\"http://www.w3.org/2005/Atom\"></feed>") == ""

suite "lenient feed validation (real-world feeds)":
  test "an RSS channel without <description> is accepted":
    let body = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>OBS</title><link>https://x/</link>" &
               "<item><title>a</title><link>https://x/a</link><pubDate>Tue, 21 Jul 2026 00:00:00 +0000</pubDate></item></channel></rss>"
    let r = parseFeed(body)
    check r.ok
    check r.items.len == 1
    check r.items[0].feedTitle == "OBS"
    check r.items[0].publishedTime.toUnix() > 0

  test "an RSS channel without title or link is still rejected":
    check parseFeedBody("<rss><channel><link>https://x/</link></channel></rss>", 10, 0).error.startsWith("malformed RSS")
    check parseFeedBody("<rss><channel><title>t</title></channel></rss>", 10, 0).error.startsWith("malformed RSS")

  test "an Atom 0.3 feed (modified / issued / created) is accepted with dates":
    let body = """<?xml version="1.0" encoding="utf-8"?>
      <feed version="0.3" xmlns="http://purl.org/atom/ns#" xml:lang="en">
      <title>QuirksBlog</title><link rel="alternate" type="text/html" href="http://q/blog/" />
      <modified>2021-09-30T15:51:54Z</modified><id>tag:q,2021:/blog//1</id>
      <entry><title>New blog</title><link rel="alternate" type="text/html" href="http://q/blog/1" />
        <modified>2026-04-03T15:51:54Z</modified><issued>2026-04-03T15:51:25Z</issued>
        <id>tag:q,2021:/blog//1.2654</id><summary type="text/plain">New blog and feed</summary></entry>
      <entry><title>Only created</title><link href="http://q/blog/2" /><created>2026-01-02T03:04:05Z</created>
        <id>tag:q,2021:/blog//2</id></entry></feed>"""
    let r = parseFeed(body)
    check r.ok
    check r.items.len == 2
    check r.items[0].link == "http://q/blog/1"
    check r.items[0].published == "2026-04-03T15:51:25Z"   # issued, before modified
    check r.items[1].published == "2026-01-02T03:04:05Z"   # created
    check r.items[1].publishedTime.toUnix() > 0

  test "an Atom feed without id and updated/modified is still rejected":
    check parseFeedBody("<feed xmlns=\"http://www.w3.org/2005/Atom\"><title>x</title></feed>", 10, 0).error.startsWith("malformed Atom")
    check parseFeedBody("<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>i</id></feed>", 10, 0).error.startsWith("malformed Atom")

  test "Atom entry date preference: published, then updated":
    let body = "<feed xmlns=\"http://www.w3.org/2005/Atom\"><id>i</id><title>t</title><updated>2024-01-01T00:00:00Z</updated>" &
               "<entry><id>1</id><title>e</title><link href=\"http://x/e\"/><updated>2024-02-02T00:00:00Z</updated>" &
               "<published>2024-01-01T12:00:00Z</published></entry></feed>"
    check parseFeed(body).items[0].published == "2024-01-01T12:00:00Z"

suite "JSON Feed":
  const jsonFeed = """{
    "version": "https://jsonfeed.org/version/1.1",
    "title": "elektro:elch", "home_page_url": "https://elektroelch.de/",
    "feed_url": "https://elektroelch.de/feed/json/", "language": "de",
    "items": [
      {"id": "https://elektroelch.de/?p=6576", "url": "https://elektroelch.de/blog/gas/",
       "title": "Gasspeicher – Teil 5", "content_html": "<p>Erster&nbsp;Absatz mit <a href=\"https://x/\">Link</a>.</p><p>Zweiter.</p><img src=\"https://elektroelch.de/img/a.jpg\">",
       "date_published": "2026-10-06T08:15:00+02:00", "tags": ["Daten", "Energie"]},
      {"id": 42, "external_url": "https://other.example/post", "content_text": "Nur Text ohne Titel",
       "date_published": "2026-10-07T10:00:00.123Z", "image": "https://x/lead.png"},
      {"id": "3", "url": "https://x/3", "title": "Mit Anhang", "summary": "Kurzfassung",
       "date_modified": "2026-10-05T00:00:00Z",
       "attachments": [{"url": "https://x/a.mp3", "mime_type": "audio/mpeg"}, {"url": "https://x/pic.jpg", "mime_type": "image/jpeg"}]},
      "not an object"
    ]}"""

  test "a JSON Feed is parsed into items, newest first":
    let r = parseFeed(jsonFeed, feedUrl = "https://elektroelch.de/feed/json/")
    check r.ok
    check r.items.len == 3
    check r.items[0].guid == "42"                      # 2026-10-07, numeric id written out
    check r.items[1].title == "Gasspeicher – Teil 5"   # 2026-10-06
    check r.items[2].title == "Mit Anhang"             # only date_modified, 2026-10-05
    check r.items[0].feedUrl == "https://elektroelch.de/feed/json/"

  test "JSON Feed fields map onto the item":
    let r = parseFeed(jsonFeed)
    let article = r.items[1]
    check article.feedTitle == "elektro:elch"
    check article.link == "https://elektroelch.de/blog/gas/"
    check article.guid == "https://elektroelch.de/?p=6576"
    check article.categories == @["Daten", "Energie"]
    check article.summary == "Erster Absatz mit Link. Zweiter."   # derived from content_html
    check article.body == "Erster Absatz mit Link. Zweiter."
    check article.imageUrl == "https://elektroelch.de/img/a.jpg"  # first <img> of the content
    check article.publishedTime.toUnix() == 1791267300            # 2026-10-06T06:15:00Z

  test "external_url, content_text, image and fractional seconds are handled":
    let item = parseFeed(jsonFeed).items[0]
    check item.link == "https://other.example/post"
    check item.title == "2026-10-07 10:00"   # untitled: its date stands in (feedbody.withPublishedTime)
    check item.summary == "Nur Text ohne Titel"
    check item.imageUrl == "https://x/lead.png"
    check item.publishedTime.toUnix() == 1791367200

  test "an explicit summary wins and an image attachment is found":
    let item = parseFeed(jsonFeed).items[2]
    check item.summary == "Kurzfassung"
    check item.imageUrl == "https://x/pic.jpg"
    check item.publishedTime.toUnix() == 1791158400

  test "maxItems and maxAgeSecs apply to JSON Feeds too":
    check parseFeed(jsonFeed, maxItems = 1).items.len == 1
    check parseFeed(jsonFeed, maxAgeSecs = 1).items.len == 0   # all three are older than a second
    check parseFeed(jsonFeed, maxItems = 2).items[0].guid == "42"

  test "a JSON Feed with a BOM and leading whitespace is read":
    check parseFeed("\xEF\xBB\xBF \n" & jsonFeed).ok

  test "an empty JSON Feed is ok with no items":
    let r = parseFeed("""{"version": "https://jsonfeed.org/version/1", "title": "t", "items": []}""")
    check r.ok
    check r.items.len == 0

  test "JSON that is no JSON Feed, broken or hostile JSON is an error, not a crash":
    check parseFeedBody("""{"items": 5, "title": "t"}""", 10, 0).error.startsWith("not a feed: JSON")
    check parseFeedBody("""{"version": "x"}""", 10, 0).error.startsWith("not a feed: JSON")
    check parseFeedBody("""{"title": "t", "items": [""", 10, 0).error.startsWith("invalid JSON")
    check parseFeedBody("{\"a\":" & "[".repeat(100_000), 10, 0).error == "invalid JSON: nested too deeply"
    check parseFeedBody("[" & "{\"a\": 1},".repeat(3) & "{}]", 10, 0).error.startsWith("not a feed: JSON")

  test "feed+json is autodiscovered":
    check findFeedLink("""<link rel="alternate" type="application/feed+json" title="x" href="https://e/feed/json/">""") ==
          "https://e/feed/json/"
    check findFeedLink("""<link rel="alternate" type="application/json+oembed" href="https://e/oembed">""") == ""
