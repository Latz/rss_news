## Feed-loader tests ported from Newsboard: scheduling, parsing, sanitising, charsets/compression,
## editorial feed order, lead-image extraction and page-image lookup.

import unittest2
import std/[times, tables, strutils, sequtils, sets]
import zippy
import feedcore

proc item(title, link: string, guid = ""): FeedItem =
  FeedItem(title: title, link: link, guid: guid, feedUrl: "f", feedTitle: "Src")

suite "fetch scheduling":
  let now = fromUnix(1_800_000_000)
  test "isDue: schedule, disabled feeds and the two bypass flags":
    var state = defaultFeedState()
    check isDue(state, now, false, false)                            # epoch 0: due
    state.nextEligibleCheck = now + initDuration(minutes = 5)
    check not isDue(state, now, false, false)
    check isDue(state, now + initDuration(minutes = 5), false, false)   # exactly at the time
    check isDue(state, now, true, false)                              # manual refresh ignores the schedule
    state.disabled = true
    check not isDue(state, now, true, false)                          # ... but not a disabled feed
    check isDue(state, now, true, true)                               # "Refresh" is the escape hatch
    check not isDue(state, now + initDuration(hours = 1), false, false)
  test "nextNoChangeCount: new items step back one, quiet polls step up to the cap's step":
    # 600 s base, 1 day cap: 600 * 1.5^n >= 86400 first at n = 13 (ceil(ln 144 / ln 1.5) = 13)
    check nextNoChangeCount(5, 600, 0, false) == 6
    check nextNoChangeCount(5, 600, 0, true) == 4
    check nextNoChangeCount(0, 600, 0, true) == 0
    check nextNoChangeCount(13, 600, 0, false) == 13
    check nextNoChangeCount(500, 600, 0, true) == 12             # a too-high stored count is clamped first
    check nextNoChangeCount(3, 600, 3600, false) == 4            # custom cap 1 h: ceil(ln 6 / ln 1.5) = 5 steps
    check nextNoChangeCount(5, 600, 3600, false) == 5
    check nextNoChangeCount(4, 90000, 0, false) == 0             # base above the cap: no backoff at all
  test "computeNextCheck: base interval, then x1.5 per unchanged poll, capped at the client's maximum":
    var state = defaultFeedState()
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 600)
    state.consecutiveNoChangeCount = 1
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 900)
    state.consecutiveNoChangeCount = 2
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 1350)
    state.consecutiveNoChangeCount = 50
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 86400)   # default cap: one day
    check computeNextCheck(state, 600, now, 7200) == now + initDuration(seconds = 7200)   # the client's own cap
    check computeNextCheck(state, 90000, now, 7200) == now + initDuration(seconds = 90000)   # never below the base
  test "computeErrorBackoffSec doubles per error and stops at six hours":
    var state = defaultFeedState()
    state.consecutiveErrorCount = 1
    check computeErrorBackoffSec(state, 600) == 1200
    state.consecutiveErrorCount = 3
    check computeErrorBackoffSec(state, 600) == 4800
    state.consecutiveErrorCount = 30
    check computeErrorBackoffSec(state, 600) == MaxErrorBackoffSec
  test "parseRetryAfter: seconds, HTTP date (future and past), garbage":
    check parseRetryAfter("120", now) == 120
    check parseRetryAfter("  45 ", now) == 45
    check parseRetryAfter("", now) == -1
    check parseRetryAfter("soon", now) == -1
    let future = (now + initDuration(minutes = 2)).utc().format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
    check parseRetryAfter(future, now) in 119 .. 121
    let past = (now - initDuration(minutes = 2)).utc().format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
    check parseRetryAfter(past, now) == 0
  test "feedHasNewItems, stampFeedUrl, conditional headers":
    let a = item("A", "http://a/1")
    let b = item("B", "http://b/2")
    let seen = toHashSet([itemKey(a)])
    check not feedHasNewItems(@[a], seen)
    check feedHasNewItems(@[a, b], seen)
    check not feedHasNewItems(@[], seen)
    check stampFeedUrl(@[a, b], "http://feed")[1].feedUrl == "http://feed"
    check buildConditionalHeaders(FeedState(etag: "\"x\"", lastModified: "yesterday")) == (etag: "\"x\"", lastModified: "yesterday")
  test "mergeFetchResults: one result per url; a failing or skipped feed keeps its last good items":
    var cache = initTable[string, seq[FeedItem]]()
    let urls = @["http://a", "http://b", "http://c", "http://d"]
    let first = mergeFetchResults(urls, @[
      FeedResult(url: "http://a", ok: true, items: @[item("A1", "http://a/1")]),
      FeedResult(url: "http://b", ok: true, items: @[item("B1", "http://b/1")])], cache)
    check first.len == 4
    check first[0].items.len == 1 and first[1].items.len == 1
    check not first[2].ok and not first[3].ok                          # skipped, nothing cached
    let second = mergeFetchResults(urls, @[
      FeedResult(url: "http://a", ok: true, notModified: true),        # 304: cached items, still ok
      FeedResult(url: "http://b", ok: false, error: "HTTP 500")], cache)   # error: cached items, ok because there is a cache
    check second[0].ok and second[0].notModified and second[0].items[0].title == "A1"
    check second[1].ok and second[1].error == "HTTP 500" and second[1].items[0].title == "B1"
    check second[2].items.len == 0
    let third = mergeFetchResults(@["http://c"], @[FeedResult(url: "http://c", ok: false, error: "boom")], cache)
    check not third[0].ok and third[0].error == "boom"
  test "withoutConditionalForUncached drops ETag / Last-Modified for feeds without items in memory":
    var states = initTable[string, FeedState]()
    states["http://a"] = FeedState(etag: "e1", lastModified: "m1")
    states["http://b"] = FeedState(etag: "e2", lastModified: "m2")
    var cached = initTable[string, seq[FeedItem]]()
    cached["http://a"] = @[item("A", "http://a/1")]
    let cleaned = withoutConditionalForUncached(states, @["http://a", "http://b"], cached)
    check cleaned["http://a"].etag == "e1"
    check cleaned["http://b"].etag == "" and cleaned["http://b"].lastModified == ""

suite "feed parsing":
  test "parsePublished: RFC 822 variants, ISO 8601, empty and garbage":
    check parsePublished("Sat, 03 Oct 2026 12:30:00 GMT").toUnix() == 1_791_030_600
    check parsePublished("Sat, 3 Oct 2026 12:30:00 GMT").toUnix() == 1_791_030_600     # single-digit day (Spiegel)
    check parsePublished("Sat, 03 Oct 2026 14:30:00 +0200").toUnix() == 1_791_030_600
    check parsePublished("2026-10-03T12:30:00Z").toUnix() == 1_791_030_600
    check parsePublished("2026-10-03T14:30:00+02:00").toUnix() == 1_791_030_600
    check parsePublished("").toUnix() == 0
    check parsePublished("gestern abend").toUnix() == 0
  test "newestFirst sorts by publish time, drops too old items and caps the count":
    let now = getTime()
    proc at(title: string, minutesAgo: int): FeedItem =
      result = item(title, "http://x/" & title)
      result.publishedTime = now - initDuration(minutes = minutesAgo)
    let mixed = @[at("old", 600), at("new", 1), at("mid", 30), at("older", 90)]
    check newestFirst(mixed, 0, 0).mapIt(it.title) == @["new", "mid", "older", "old"]
    check newestFirst(mixed, 2, 0).mapIt(it.title) == @["new", "mid"]
    check newestFirst(mixed, 0, 3600).mapIt(it.title) == @["new", "mid"]              # max age 1 h: 90 and 600 minutes are out
    check newestFirst(mixed, 0, 7200).mapIt(it.title) == @["new", "mid", "older"]
    check newestFirst(mixed, 1, 7200).mapIt(it.title) == @["new"]                     # filter first, then the cap
  test "preRepairXml escapes bare ampersands, keeps real entities and strips a BOM":
    check preRepairXml("a & b") == "a &amp; b"
    check preRepairXml("a &amp; b &lt; c &#65; &#x41;") == "a &amp; b &lt; c &#65; &#x41;"
    check preRepairXml("Q&A &copy; 2026") == "Q&amp;A &amp;copy; 2026"               # unknown named entity: escaped
    check preRepairXml("\xEF\xBB\xBF<rss/>") == "<rss/>"
    check preRepairXml("tail &") == "tail &amp;"
  const goodRss = """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://t</link><description>d</description>
    <item><title>Alt &amp; Neu</title><link>http://t/1</link><description><![CDATA[Teaser <b>fett</b> &amp; mehr]]></description>
      <pubDate>Sat, 03 Oct 2026 10:00:00 GMT</pubDate><guid>g1</guid></item>
    <item><title>Neuer</title><link>http://t/2</link><pubDate>Sat, 03 Oct 2026 12:00:00 GMT</pubDate></item>
    <item><title>Ohne Datum & mit bare ampersand</title><link>http://t/3</link></item></channel></rss>"""
  test "parseFeedBody: every item keeps its link, whether plain or in CDATA (a link-less headline is unclickable)":
    let cdataRss = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>T</title><link>http://t</link><description>d</description>" &
      "<item><title>Eins</title><link><![CDATA[https://t/eins]]></link><guid>1</guid></item>" &
      "<item><title>Zwei</title><link>https://t/zwei</link><guid>2</guid></item></channel></rss>"
    let parsed = parseFeedBody(cdataRss, 10, 0)
    check parsed.ok and parsed.items.len == 2
    for item in parsed.items: check item.link.startsWith("https://t/")
  test "RSS: items parsed, newest first, markup stripped, bare ampersand repaired, cap honoured":
    let parsed = parseFeedBody(goodRss, 10, 0)
    check parsed.ok and parsed.items.len == 3
    check parsed.items[0].title == "Neuer" and parsed.items[1].title == "Alt & Neu"
    check parsed.items[1].summary == "Teaser fett & mehr" and parsed.items[1].guid == "g1"
    check parsed.items[2].title == "Ohne Datum & mit bare ampersand" and parsed.items[2].publishedTime.toUnix() == 0
    check parsed.items[0].feedTitle == "T"
    check parseFeedBody(goodRss, 2, 0).items.len == 2
  test "Atom: entries parsed, published falls back to updated":
    let atom = """<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><id>i</id><title>T</title><updated>2026-10-03T00:00:00Z</updated>
      <entry><id>e1</id><title>Eins</title><link href="http://t/1"/><updated>2026-10-03T12:00:00Z</updated><summary>S</summary></entry>
      <entry><id>e2</id><title>Zwei</title><link href="http://t/2"/><published>2026-10-03T08:00:00Z</published><updated>2026-10-03T09:00:00Z</updated></entry></feed>"""
    let parsed = parseFeedBody(atom, 10, 0)
    check parsed.ok and parsed.items.len == 2
    check parsed.items[0].title == "Eins" and parsed.items[0].link == "http://t/1" and parsed.items[0].summary == "S"
    check parsed.items[1].publishedTime.toUnix() == parsePublished("2026-10-03T08:00:00Z").toUnix()   # published beats updated
  test "invalid input gives ok = false with a reason":
    check not parseFeedBody("<rss><channel>", 10, 0).ok
    check "invalid XML" in parseFeedBody("not xml at all <<<", 10, 0).error
    check "malformed RSS" in parseFeedBody("<rss><channel><title>x</title></channel></rss>", 10, 0).error
    check "malformed Atom" in parseFeedBody("<feed><title>x</title></feed>", 10, 0).error
    check "unrecognized feed format" in parseFeedBody("<opml><body/></opml>", 10, 0).error
    check not parseFeedBody("", 10, 0).ok

suite "text sanitising":
  test "tags are stripped, whitespace collapsed":
    check sanitizeToPlainText("<p>Hallo   <b>Welt</b>\n\n  und <i>mehr</i></p>") == "Hallo Welt und mehr"
    check sanitizeToPlainText("") == ""
    check sanitizeToPlainText("   \n\t ") == ""
  test "entities: named, decimal, hex; invalid ones stay literal":
    check sanitizeToPlainText("Tom &amp; Jerry &lt;3 &quot;x&quot; &apos;y&apos;") == "Tom & Jerry <3 \"x\" 'y'"
    check sanitizeToPlainText("&#65;&#x42;&#233;") == "ABé"
    check sanitizeToPlainText("a&nbsp;b") == "a b"
    check sanitizeToPlainText("&unknown; &#99999999; &#xD800;") == "&unknown; &#99999999; &#xD800;"
  test "script / style bodies and comments vanish, malformed markup does not eat the rest":
    check sanitizeToPlainText("vor<script>alert(1)</script>nach") == "vornach"
    check sanitizeToPlainText("a<STYLE type='x'>p{color:red}</STYLE>b") == "ab"
    check sanitizeToPlainText("a<!-- kommentar -->b") == "ab"
    check sanitizeToPlainText("a < b und c") == "a < b und c"            # no closing '>': literal text
    check sanitizeToPlainText("text<!-- never closed") == "text"
    check sanitizeToPlainText("x<script>never closed") == "x"
    check sanitizeToPlainText("<img src='tracker.gif' onerror='x()'>Bild") == "Bild"

suite "charsets and compression":
  test "detectCharset: header first, then BOM, then the XML declaration":
    check detectCharset("text/xml; charset=ISO-8859-1", "") == "iso-8859-1"
    check detectCharset("application/rss+xml; charset=\"UTF-8\"; foo=bar", "") == "utf-8"
    check detectCharset("text/xml", "\xEF\xBB\xBF<rss/>") == "utf-8"
    check detectCharset("", "\xFF\xFE<\0r\0") == "utf-16le"
    check detectCharset("", "\xFE\xFF\0<") == "utf-16be"
    check detectCharset("", "<?xml version=\"1.0\" encoding=\"windows-1252\"?><rss/>") == "windows-1252"
    check detectCharset("", "<?xml version='1.0' encoding='ISO-8859-15' ?>") == "iso-8859-15"
    check detectCharset("text/xml; charset=utf-8", "<?xml version=\"1.0\" encoding=\"latin1\"?>") == "utf-8"   # header wins
    check detectCharset("text/xml", "<rss/>") == ""
    check detectCharset("", "x") == ""
  test "transcodeToUtf8: latin-1, windows-1252, UTF-16, BOM, unknown names":
    check transcodeToUtf8("M\xFCnchen", "iso-8859-1") == "München"
    check transcodeToUtf8("Preis: 5\x80", "windows-1252") == "Preis: 5€"
    check transcodeToUtf8("h\0i\0", "utf-16le") == "hi"
    check transcodeToUtf8("\0h\0i", "utf-16be") == "hi"
    check transcodeToUtf8("\xEF\xBB\xBFtext", "utf-8") == "text"
    check transcodeToUtf8("\xEF\xBB\xBFtext", "") == "text"
    check transcodeToUtf8("plain", "klingon") == "plain"                  # unknown: untouched
    check transcodeToUtf8("", "iso-8859-1") == ""
    check transcodeToUtf8("ä", "utf-8") == "ä"
  test "decompressBody: gzip, zlib and raw deflate, unknown encodings, broken data never raise":
    let text = "Newsboard " & "feed body ".repeat(50)
    check decompressBody(compress(text, dataFormat = dfGzip), "gzip") == text
    check decompressBody(compress(text, dataFormat = dfGzip), "X-GZIP") == text
    check decompressBody(compress(text, dataFormat = dfZlib), "deflate") == text
    check decompressBody(compress(text, dataFormat = dfDeflate), "deflate") == text      # servers that send raw deflate
    check decompressBody(text, "identity") == text
    check decompressBody(text, "") == text
    check decompressBody("", "gzip") == ""
    check decompressBody("this is not gzip", "gzip") == "this is not gzip"
    check decompressBody("this is not brotli", "br") == "this is not brotli"
    let truncated = compress(text, dataFormat = dfGzip)
    check decompressBody(truncated[0 ..< truncated.len div 2], "gzip") == truncated[0 ..< truncated.len div 2]

suite "editorial feed order":
  let base = fromUnix(1_790_000_000)
  proc dated(title: string, minutes: int): FeedItem =
    result = item(title, "http://e/" & title, guid = title)
    result.publishedTime = base + initDuration(minutes = minutes)
  test "isEditorialOrder: newest-first and oldest-first feeds are chronological, a shuffled one is editorial":
    check not isEditorialOrder(@[dated("a", 50), dated("b", 40), dated("c", 30), dated("d", 20), dated("e", 10)])
    check not isEditorialOrder(@[dated("a", 10), dated("b", 20), dated("c", 30), dated("d", 40), dated("e", 50)])
    check isEditorialOrder(@[dated("a", 10), dated("b", 50), dated("c", 20), dated("d", 40), dated("e", 30), dated("f", 5)])
    check not isEditorialOrder(@[dated("a", 10), dated("b", 50), dated("c", 20)])          # too few items
    # newest first with two updated (re-dated) items, like the Tagesschau feed: still chronological
    check not isEditorialOrder(@[dated("a", 100), dated("b", 90), dated("c", 120), dated("d", 70), dated("e", 60),
                                 dated("f", 50), dated("g", 95), dated("h", 30), dated("i", 20), dated("j", 10)])
    check not isEditorialOrder(@[item("a", "http://e/a"), item("b", "http://e/b"), item("c", "http://e/c"),
                                 item("d", "http://e/d"), item("e", "http://e/e")])      # no dates: no statement
  proc rssWith(order: seq[(string, string)]): string =
    result = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>T</title><link>l</link><description>d</description>"
    for (title, date) in order:
      result.add("<item><title>" & title & "</title><link>http://e/" & title & "</link><guid>" & title &
                 "</guid><pubDate>" & date & "</pubDate></item>")
    result.add("</channel></rss>")
  test "parseFeedBody stamps the document position only for editorial feeds, before sorting by time":
    let shuffled = rssWith(@[("Top", "Sat, 03 Oct 2026 08:00:00 GMT"), ("Zwei", "Sat, 03 Oct 2026 12:00:00 GMT"),
                             ("Drei", "Sat, 03 Oct 2026 09:00:00 GMT"), ("Vier", "Sat, 03 Oct 2026 11:00:00 GMT"),
                             ("Fuenf", "Sat, 03 Oct 2026 10:00:00 GMT")])
    let items = parseFeedBody(shuffled, 10, 0).items
    check items[0].title == "Zwei"                                        # newest first after sorting ...
    for headline in items:
      if headline.title == "Top": check headline.feedPos == 1            # ... but the editors' first place is kept
      if headline.title == "Zwei": check headline.feedPos == 2
    let chronological = rssWith(@[("A", "Sat, 03 Oct 2026 12:00:00 GMT"), ("B", "Sat, 03 Oct 2026 11:00:00 GMT"),
                                  ("C", "Sat, 03 Oct 2026 10:00:00 GMT"), ("D", "Sat, 03 Oct 2026 09:00:00 GMT"),
                                  ("E", "Sat, 03 Oct 2026 08:00:00 GMT")])
    check parseFeedBody(chronological, 10, 0).items.allIt(it.feedPos == 0)
suite "hero image":
  proc rss(itemInner: string): string =
    "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:media=\"http://search.yahoo.com/mrss/\"><channel><title>T</title><link>l</link><description>d</description>" &
      "<item><title>A</title><link>http://x/a</link>" & itemInner & "</item></channel></rss>"
  proc imageOf(itemInner: string): string = parseFeedBody(rss(itemInner), 10, 0).items[0].imageUrl
  test "firstImageSrc: quotes, case, protocol-relative, data URIs skipped":
    check firstImageSrc("<p>x</p><IMG alt='a' SRC=\"http://h/a.jpg\">") == "http://h/a.jpg"
    check firstImageSrc("<img src='//cdn.x/p.png' />") == "https://cdn.x/p.png"
    check firstImageSrc("<img src=\"data:image/png;base64,AAAA\"><img src=\"https://h/b.jpg\">") == "https://h/b.jpg"
    check firstImageSrc("no images <b>here</b>") == "" and firstImageSrc("<img src=") == ""
  test "feed image sources, in order: enclosure, media:content, media:thumbnail, <img> in content":
    check imageOf("<enclosure url=\"http://h/e.jpg\" type=\"image/jpeg\" length=\"1\"/>") == "http://h/e.jpg"
    check imageOf("<enclosure url=\"http://h/e.mp3\" type=\"audio/mpeg\"/>") == ""
    check imageOf("<media:content url=\"http://h/m.jpg\" medium=\"image\"/>") == "http://h/m.jpg"
    check imageOf("<media:content url=\"http://h/clip.mp4\" medium=\"video\"/>") == ""
    check imageOf("<media:content url=\"http://h/p.PNG?w=1\"/>") == "http://h/p.PNG?w=1"
    check imageOf("<media:thumbnail url=\"http://h/t.jpg\"/>") == "http://h/t.jpg"
    check imageOf("<description><![CDATA[<p>Hi</p><img src=\"https://h/d.jpg\">]]></description>") == "https://h/d.jpg"
    check imageOf("<media:thumbnail url=\"http://h/t.jpg\"/><description>&lt;img src=\"http://h/d.jpg\"&gt;</description>") == "http://h/t.jpg"
    check imageOf("<enclosure url=\"ftp://h/e.jpg\" type=\"image/jpeg\"/>") == ""
    check imageOf("<media:thumbnail url=\"http://h/logo.svg\"/>") == ""
  test "the kind decides, not the document order; within a kind the first usable one":
    check imageOf("<media:thumbnail url=\"http://h/t.jpg\"/><media:content url=\"http://h/m.jpg\" medium=\"image\"/>" &
                  "<enclosure url=\"http://h/e.jpg\" type=\"image/jpeg\"/>") == "http://h/e.jpg"
    check imageOf("<media:thumbnail url=\"http://h/t.jpg\"/><media:content url=\"http://h/m.jpg\" medium=\"image\"/>") ==
          "http://h/m.jpg"
    check imageOf("<enclosure url=\"ftp://h/a.jpg\" type=\"image/jpeg\"/><enclosure url=\"http://h/b.jpg\" type=\"image/jpeg\"/>") ==
          "http://h/b.jpg"
    check imageOf("<media:group><media:content url=\"http://h/v.mp4\" medium=\"video\"/>" &
                  "<media:content url=\"http://h/g.jpg\" medium=\"image\"/><media:thumbnail url=\"http://h/gt.jpg\"/></media:group>") ==
          "http://h/g.jpg"
  test "thumbnail variant: smallest offered width >= 320, else media:thumbnail, else none (= imageUrl)":
    proc thumbOf(itemInner: string): string = parseFeedBody(rss(itemInner), 10, 0).items[0].thumbUrl
    # Guardian: three widths, the first (140) is the lead image
    check thumbOf("<media:content width=\"140\" url=\"http://g/a.jpg?width=140\"/><media:content width=\"460\" url=\"http://g/a.jpg?width=460\"/>" &
                  "<media:content width=\"700\" url=\"http://g/a.jpg?width=700\"/>") == "http://g/a.jpg?width=460"
    # Ars Technica: the original as media:content, a 500x500 crop as media:thumbnail
    check thumbOf("<media:content medium=\"image\" type=\"image/jpeg\" url=\"http://a/x.jpeg\"/>" &
                  "<media:thumbnail height=\"500\" url=\"http://a/x-500x500.jpeg\" width=\"500\"/>") == "http://a/x-500x500.jpeg"
    # BBC: only a 240 px thumbnail, which is the lead image itself
    check thumbOf("<media:thumbnail width=\"240\" height=\"134\" url=\"http://b/240/x.jpg\"/>") == ""
    # The Register: enclosure and thumbnail are the same address
    check thumbOf("<enclosure url=\"http://r/?id=5&amp;width=800\" type=\"image/jpeg\"/><media:thumbnail url=\"http://r/?id=5&amp;width=800\"/>") == ""
    check thumbOf("<enclosure url=\"http://h/e.jpg\" type=\"image/jpeg\"/>") == ""
    check thumbOf("<media:content url=\"http://h/v.mp4\" medium=\"video\" width=\"640\"/>") == ""

  test "Atom: enclosure link and <img> in content":
    let atom = "<?xml version=\"1.0\"?><feed xmlns=\"http://www.w3.org/2005/Atom\"><id>i</id><title>T</title><updated>2026-01-01T00:00:00Z</updated>" &
               "<entry><id>1</id><title>A</title><link href=\"http://x/a\"/><link rel=\"enclosure\" type=\"image/png\" href=\"http://h/e.png\"/><updated>2026-01-01T00:00:00Z</updated></entry>" &
               "<entry><id>2</id><title>B</title><link href=\"http://x/b\"/><updated>2026-01-01T00:00:00Z</updated><content type=\"html\">&lt;img src=\"http://h/c.jpg\"&gt;</content></entry></feed>"
    var urls: seq[string]
    for item in parseFeedBody(atom, 10, 0).items: urls.add(item.imageUrl)
    check "http://h/e.png" in urls and "http://h/c.jpg" in urls

suite "page image":
  const page = "http://news.example/artikel/1"
  test "og:image: either attribute order and quote style, entities decoded":
    check findPageImage("""<head><meta property="og:image" content="http://cdn.x/a.jpg?w=1&amp;h=2"></head>""", page) == "http://cdn.x/a.jpg?w=1&h=2"
    check findPageImage("<head><meta content='http://cdn.x/b.jpg' property='og:image' /></head>", page) == "http://cdn.x/b.jpg"
    check findPageImage("""<head><META NAME="og:image" CONTENT="https://cdn.x/c.png"></head>""", page) == "https://cdn.x/c.png"
    check findPageImage("<head><meta property=og:image content=http://cdn.x/d.jpg></head>", page) == "http://cdn.x/d.jpg"
  test "relative and protocol-relative urls are resolved against the page":
    check findPageImage("""<meta property="og:image" content="//cdn.x/e.jpg">""", page) == "https://cdn.x/e.jpg"
    check findPageImage("""<meta property="og:image" content="/img/f.jpg">""", page) == "http://news.example/img/f.jpg"
    check findPageImage("""<meta property="og:image" content="bild/g.jpg">""", page) == "http://news.example/artikel/bild/g.jpg"
  test "priority: og:image before twitter:image before link image_src; junk is skipped":
    check findPageImage("""<meta name="twitter:image" content="http://t.x/t.jpg"><meta property="og:image" content="http://o.x/o.jpg">""", page) == "http://o.x/o.jpg"
    check findPageImage("""<meta name="twitter:image" content="http://t.x/t.jpg">""", page) == "http://t.x/t.jpg"
    check findPageImage("""<link rel="image_src" href="http://l.x/l.jpg">""", page) == "http://l.x/l.jpg"
    check findPageImage("""<meta property="og:image" content="http://x/logo.svg"><meta name="twitter:image" content="http://t.x/t.jpg">""", page) == "http://t.x/t.jpg"
    check findPageImage("""<meta property="og:image" content="data:image/png;base64,AAAA">""", page) == ""
    check findPageImage("""<meta property="og:title" content="Titel"><title>x</title>""", page) == ""
    check findPageImage("", page) == ""
  test "only the head is searched":
    check findPageImage("""<head></head><body><meta property="og:image" content="http://x/late.jpg"></body>""", page) == ""
    check findPageImage("""<meta property="og:image" content="http://x/ok.jpg"></head><body></body>""", page) == "http://x/ok.jpg"


suite "standalone parser":
  test "parseFeed: charset from the header, url stamped, limits applied":
    let rss = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>T</title><link>l</link><description>d</description>" &
              "<item><title>M\xFCnchen</title><link>http://x/1</link><pubDate>Sat, 03 Oct 2026 12:00:00 GMT</pubDate></item>" &
              "<item><title>Zwei</title><link>http://x/2</link><pubDate>Sat, 03 Oct 2026 11:00:00 GMT</pubDate></item></channel></rss>"
    let parsed = parseFeed(rss, "text/xml; charset=iso-8859-1", maxItems = 1, feedUrl = "http://x/feed")
    check parsed.ok and parsed.items.len == 1
    check parsed.items[0].title == "München" and parsed.items[0].feedUrl == "http://x/feed"
    check not parseFeed("<html/>").ok

suite "computeErrorBackoffSec: transport failures":
  test "the first retry waits the plain interval, doubling starts with the second":
    check computeErrorBackoffSec(FeedState(consecutiveErrorCount: 1), 600, firstRetryAtBase = true) == 600
    check computeErrorBackoffSec(FeedState(consecutiveErrorCount: 2), 600, firstRetryAtBase = true) == 1200
    check computeErrorBackoffSec(FeedState(consecutiveErrorCount: 1), 600) == 1200
