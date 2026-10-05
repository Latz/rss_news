## Tests for the plumbing around the board: feed scheduling and parsing, text sanitising, charsets and
## compression, HTTP helpers, config / storage details and the window geometry. (The ranking, AI and
## signal logic is covered by test_core.nim.)

import std/[unittest, json, times, tables, os, strutils, sequtils, sets]
import zippy
import newsboard/[model, dedup, store, config, atomicwrite]
import newsboard/fetcher/[fetchschedule, feedbody, feedparse, htmlsanitize, charset, compression, winhttp]
import newsboard/ui/[layout, dialogkit, palette]

proc item(title, link: string, guid = ""): Headline =
  Headline(title: title, link: link, guid: guid, feedUrl: "f", feedTitle: "Src")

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
  test "computeNextCheck: base interval, then x1.5 per unchanged poll, capped at x8":
    var state = defaultFeedState()
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 600)
    state.consecutiveNoChangeCount = 1
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 900)
    state.consecutiveNoChangeCount = 2
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 1350)
    state.consecutiveNoChangeCount = 50
    check computeNextCheck(state, 600, now) == now + initDuration(seconds = 4800)   # 8 x 600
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
    let seen = toHashSet([headlineKey(a)])
    check not feedHasNewItems(@[a], seen)
    check feedHasNewItems(@[a, b], seen)
    check not feedHasNewItems(@[], seen)
    check stampFeedUrl(@[a, b], "http://feed")[1].feedUrl == "http://feed"
    check buildConditionalHeaders(FeedState(etag: "\"x\"", lastModified: "yesterday")) == (etag: "\"x\"", lastModified: "yesterday")
  test "mergeFetchResults: one result per url; a failing or skipped feed keeps its last good items":
    var cache = initTable[string, seq[Headline]]()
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
    var cached = initTable[string, seq[Headline]]()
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
    proc at(title: string, minutesAgo: int): Headline =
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
    check "unrecognized feed format" in parseFeedBody("<html><body/></html>", 10, 0).error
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

suite "http helpers":
  test "parseRawHeaders: lower-cased keys, trimmed values, bad lines skipped, last duplicate wins":
    let headers = parseRawHeaders("Content-Type: text/xml; charset=utf-8\r\nETag:  \"abc\" \r\nno colon line\r\n\r\nX-Dup: 1\r\nx-dup: 2\r\n: empty key\r\n")
    check headers["content-type"] == "text/xml; charset=utf-8"
    check headers["etag"] == "\"abc\""
    check headers["x-dup"] == "2"
    check headers.len == 3
    check parseRawHeaders("").len == 0
  test "proxyForWinHttp: host:port without scheme or trailing slash":
    check proxyForWinHttp("http://proxy.local:8080/") == "proxy.local:8080"
    check proxyForWinHttp("HTTPS://proxy.local:8080") == "proxy.local:8080"
    check proxyForWinHttp("  proxy.local:3128 ") == "proxy.local:3128"
    check proxyForWinHttp("") == ""

suite "config details":
  test "parseFeeds: trims, drops broken entries, de-duplicates categories, falls back to the defaults":
    let parsed = parseFeeds("""{"categories": ["  A ", "A", 5, ""], "feeds": [
      {"url": " http://one "}, {"name": "no url"}, {"url": 7}, "junk", {"url": "http://two", "name": "Zwei", "category": "B", "enabled": false}]}""")
    check parsed.feeds.mapIt(it.url) == @["http://one", "http://two"]
    check parsed.feeds[0].enabled and not parsed.feeds[1].enabled
    check parsed.categories == @["A", "B"]                             # trimmed, unique, feed categories appended
    check enabledUrls(parsed) == @["http://one"]
    check feedFor(parsed, "http://two").name == "Zwei"
    check feedFor(parsed, "http://unknown").enabled and feedFor(parsed, "http://unknown").name == ""
    check parseFeeds("not json").feeds.len == defaultFeeds().feeds.len
    check parseFeeds("""{"feeds": []}""").feeds.len == defaultFeeds().feeds.len
    check parseFeeds("[]").feeds.len == defaultFeeds().feeds.len
  test "feedsToJson and parseFeeds round trip":
    let original = FeedsConfig(categories: @["X"], feeds: @[FeedDef(url: "http://x", name: "Ex", category: "X", enabled: true)])
    check parseFeeds($feedsToJson(original)).feeds == original.feeds
  test "settings: every field survives a file round trip; missing and broken files give the defaults":
    let path = getTempDir() / "nb_settings_roundtrip.json"
    defer: removeFile(path)
    var settings = defaultSettings()
    settings.refreshMinutes = 25; settings.subRows = 7; settings.alwaysOnTop = true; settings.windowX = -50
    settings.heroHoldHours = 5; settings.heroBreakScore = 9; settings.minTeaserChars = 80
    settings.ai.model = "gpt-4.1"; settings.ai.minScore = 4; settings.ai.interests = "Energie"
    settings.ai.preferredCategories = @["Politik"]; settings.ai.useClicks = false; settings.ai.clusterThreshold = 0.9
    saveSettings(settings, path)
    let loaded = loadSettings(path)
    check loaded.refreshMinutes == 25 and loaded.subRows == 7 and loaded.alwaysOnTop and loaded.windowX == -50
    check loaded.heroHoldHours == 5 and loaded.heroBreakScore == 9 and loaded.minTeaserChars == 80
    check loaded.ai.model == "gpt-4.1" and loaded.ai.minScore == 4 and loaded.ai.interests == "Energie"
    check loaded.ai.preferredCategories == @["Politik"] and not loaded.ai.useClicks and loaded.ai.clusterThreshold == 0.9
    check loadSettings(getTempDir() / "nb_no_such_settings.json").refreshMinutes == defaultSettings().refreshMinutes
    writeFile(path, "{ broken")
    check loadSettings(path).refreshMinutes == defaultSettings().refreshMinutes
  test "settings: wrong types are ignored, numbers clamped":
    let parsed = parseSettings("""{"refreshMinutes": "fast", "subRows": 99, "feedTimeoutSec": 1, "alwaysOnTop": "yes",
                                  "ai": {"maxBatch": 100000, "clusterThreshold": 5, "model": 3}}""")
    check parsed.refreshMinutes == defaultSettings().refreshMinutes
    check parsed.subRows == 7 and parsed.feedTimeoutSec == 3                      # clamped to 5..7 and 3..120
    check not parsed.alwaysOnTop
    check parsed.ai.maxBatch == 100 and parsed.ai.clusterThreshold == 0.99 and parsed.ai.model == defaultSettings().ai.model
  test "API key: the settings value wins, the environment variable is the fallback":
    let saved = getEnv("OPENAI_API_KEY")
    defer: putEnv("OPENAI_API_KEY", saved)
    putEnv("OPENAI_API_KEY", " env-key ")
    check effectiveApiKey(AiSettings(apiKey: "  own-key ")) == "own-key"
    check effectiveApiKey(AiSettings(apiKey: "   ")) == "env-key"
    check aiAvailable(AiSettings(enabled: true, apiKey: ""))
    check not aiAvailable(AiSettings(enabled: false, apiKey: "x"))
    putEnv("OPENAI_API_KEY", "")
    check not aiAvailable(AiSettings(enabled: true, apiKey: ""))
    check aiAvailable(AiSettings(enabled: true, apiKey: "k"))

suite "storage details":
  test "writeFileAtomic replaces a file without leaving the temporary one behind":
    let path = getTempDir() / "nb_atomic_test.txt"
    defer: removeFile(path)
    writeFileAtomic(path, "first")
    writeFileAtomic(path, "second")
    check readFile(path) == "second" and not fileExists(path & ".tmp")
  test "seen.json: non-integer values and garbage are ignored; saving keeps the newest 2000":
    check parseSeen("""{"a": 1, "b": "x", "c": 3.5, "d": 4}""") == {"a": 1'i64, "d": 4'i64}.toTable
    check parseSeen("nonsense").len == 0 and parseSeen("[1, 2]").len == 0
    let path = getTempDir() / "nb_seen_test.json"
    defer: removeFile(path)
    var seen = initTable[string, int64]()
    for i in 0 ..< MaxSeenKeys + 50: seen["k" & $i] = i.int64
    saveSeen(seen, path)
    let loaded = loadSeen(path)
    check loaded.len == MaxSeenKeys and "k" & $(MaxSeenKeys + 49) in loaded and "k0" notin loaded
  test "clicks.json and feedstate.json round trip; garbage gives empty results":
    let clicksPath = getTempDir() / "nb_clicks_test.json"
    let statePath = getTempDir() / "nb_feedstate_test.json"
    defer:
      removeFile(clicksPath)
      removeFile(statePath)
    let clicks = @[ClickEntry(title: "Titel mit \"Quotes\"", source: "Quelle", category: "Kat", time: 1_790_000_000)]
    saveClicks(clicks, clicksPath)
    check loadClicks(clicksPath) == clicks
    var states = initTable[string, FeedState]()
    states["http://a"] = FeedState(etag: "e", lastModified: "m", consecutiveNoChangeCount: 3, consecutiveErrorCount: 2,
                                   consecutive404Count: 1, lastStatus: 200, disabled: true,
                                   lastCheckedAt: fromUnix(100), lastSuccessAt: fromUnix(90), nextEligibleCheck: fromUnix(500))
    saveFeedStates(states, statePath)
    let loaded = loadFeedStates(statePath)
    check loaded["http://a"] == states["http://a"]
    writeFile(clicksPath, "garbage")
    writeFile(statePath, "garbage")
    check loadClicks(clicksPath).len == 0 and loadFeedStates(statePath).len == 0
  test "token formatting and the daily usage text":
    check formatTokens(0) == "0" and formatTokens(999) == "999"
    check formatTokens(1500) == "1,5k" and formatTokens(12_345) == "12,3k"
    let now = getTime()
    var day = UsageDay()
    check usageText(day, now) == ""                                   # nothing used today
    addUsage(day, TokenUsage(promptTokens: 1000, cachedTokens: 500, completionTokens: 200), now = now)
    check usageText(day, now) == "heute 1,2k Tokens (50 % gecacht)"
    check usageText(day, now + initDuration(days = 2)) == ""          # another day: the counter shows nothing

suite "window geometry":
  test "Box.contains: left/top edges inside, right/bottom edges outside":
    let box = Box(x: 10, y: 20, w: 30, h: 40)
    check box.contains(10, 20) and box.contains(39.9, 59.9)
    check not box.contains(40, 30) and not box.contains(20, 60) and not box.contains(9.9, 30)
  test "computeRegions: tab bar, hero, status bar and the rows between them":
    let regions = computeRegions(640, 480, 6)
    check regions.tabBar == Box(x: 0, y: 0, w: 640, h: TabBarH)
    check regions.closeBtn.x == 640 - TabBarH and regions.gearBtn.x == 640 - 2 * TabBarH
    check regions.status.y == 480 - StatusH and regions.status.w == 640
    check regions.hero.x == Pad and regions.hero.w == 640 - 2 * Pad and regions.hero.h == HeroH
    check regions.rows.len == 6
    for index, row in regions.rows:
      check row.x == Pad and row.w == 640 - 2 * Pad
      check row.y >= regions.hero.y + regions.hero.h and row.y + row.h <= regions.status.y
      if index > 0: check abs(row.y - (regions.rows[index - 1].y + regions.rows[index - 1].h)) < 0.01   # stacked without gaps
    check computeRegions(640, 480, 5).rows[0].h >= computeRegions(640, 480, 7).rows[0].h   # fewer rows: taller rows
    check computeRegions(640, 200, 6).rows[0].h == 24                  # a short window keeps the minimum row height
    check computeRegions(640, 2000, 6).rows[0].h == 40                 # ... and a tall one the maximum
  test "rowAt maps a point to the row under it, -1 elsewhere":
    let regions = computeRegions(640, 480, 6)
    let second = regions.rows[1]
    check rowAt(regions, second.x + 5, second.y + second.h / 2) == 1
    check rowAt(regions, 0, second.y + 1) == -1                         # left of the rows
    check rowAt(regions, second.x + 5, regions.hero.y) == -1            # in the hero
  test "tabNames puts \"Alle\" first; clipTitle cuts on rune boundaries":
    check tabNames(@["A", "B"]) == @[AllTab, "A", "B"] and tabNames(@[]) == @[AllTab]
    check clipTitle("  kurz  ", 20) == "kurz"
    check clipTitle("äöüß weiter", 4) == "äöüß…"
    check clipTitle("123456", 6) == "123456"

suite "editorial feed order":
  let base = fromUnix(1_790_000_000)
  proc dated(title: string, minutes: int): Headline =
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
  test "updateFeedRanks follows the feed; topSince starts near the top and ends when the story slides out":
    let now = fromUnix(1_790_000_000)
    var board = @[item("A", "http://e/a"), item("B", "http://e/b"), item("C", "http://e/c")]
    var fetchedA = item("A", "http://e/a"); fetchedA.feedPos = 2
    var fetchedB = item("B", "http://e/b"); fetchedB.feedPos = 9
    updateFeedRanks(board, @[fetchedA, fetchedB], now)
    check board[0].feedPos == 2 and board[0].topSince == now.toUnix()
    check board[1].feedPos == 9 and board[1].topSince == 0
    check board[2].feedPos == 0 and board[2].topSince == 0               # not fetched: unchanged
    fetchedA.feedPos = 4
    updateFeedRanks(board, @[fetchedA], now + initDuration(hours = 1))
    check board[0].feedPos == 4 and board[0].topSince == now.toUnix()   # still near the top: the start time stays
    fetchedA.feedPos = 20
    updateFeedRanks(board, @[fetchedA], now + initDuration(hours = 2))
    check board[0].topSince == 0
  test "feedPos and topSince survive the article cache; old files load as 0":
    var h = item("A", "http://e/a")
    h.feedPos = 3
    h.topSince = 1_790_000_000
    let restored = headlineFromJson(toJson(h))
    check restored.feedPos == 3 and restored.topSince == 1_790_000_000
    let old = headlineFromJson(%*{"title": "alt"})
    check old.feedPos == 0 and old.topSince == 0

suite "settings dialog state":
  test "providerIndexFor: the official OpenAI endpoint (or none) is OpenAI, anything else a compatible one":
    check providerIndexFor("") == 0
    check providerIndexFor(DefaultBaseUrl) == 0
    check providerIndexFor("HTTPS://api.openai.com/v1/") == 0
    check providerIndexFor("http://localhost:11434/v1") == 1
    check providerIndexFor("https://openrouter.ai/api/v1") == 1
  test "mergeDraft: the main window's fields on top, everything no dialog shows stays as it was":
    var draft = defaultSettings().ai
    draft.snippetChars = 400; draft.maxAgeHours = 12; draft.embeddings = true; draft.embeddingModel = "emb-x"
    draft.clusterThreshold = 0.9; draft.maxBatch = 25; draft.timeoutSec = 90
    draft.baseUrl = "http://localhost:11434/v1"; draft.reasoning = true          # applied by the advanced window
    let saved = mergeDraft(draft, MainValues(enabled: false, useClicks: false, apiKey: "k", model: "m",
                                             interests: "Energie", minScore: 42, preferredCategories: @["Politik"]))
    check not saved.enabled and not saved.useClicks and saved.apiKey == "k" and saved.model == "m"
    check saved.interests == "Energie" and saved.preferredCategories == @["Politik"]
    check saved.minScore == 10                                                     # clamped
    check saved.snippetChars == 400 and saved.maxAgeHours == 12 and saved.embeddings and saved.embeddingModel == "emb-x"
    check saved.clusterThreshold == 0.9 and saved.maxBatch == 25 and saved.timeoutSec == 90
    check saved.baseUrl == "http://localhost:11434/v1" and saved.reasoning

suite "feed list editing":
  test "feedNameFromUrl: host without www / feeds / rss prefix":
    check feedNameFromUrl("https://www.tagesschau.de/feed.xml") == "tagesschau.de"
    check feedNameFromUrl("https://feeds.arstechnica.com/arstechnica/index") == "arstechnica.com"
    check feedNameFromUrl("not a url") == "not a url"
  test "cleanFeeds: trims, drops invalid and duplicate URLs, names unnamed feeds, keeps category and enabled":
    let cleaned = cleanFeeds(@[
      FeedDef(url: "  https://www.heise.de/rss/heise-atom.xml ", name: " heise ", category: "Technik", enabled: false),
      FeedDef(url: "HTTPS://WWW.HEISE.DE/rss/heise-atom.xml/", name: "doppelt", enabled: true),
      FeedDef(url: "ftp://example.org/feed", name: "ftp", enabled: true),
      FeedDef(url: "", name: "leer", enabled: true),
      FeedDef(url: "https://", name: "kein Host", enabled: true),
      FeedDef(url: "http://example.org/rss", name: "", enabled: true)])
    check cleaned.len == 2
    check cleaned[0].url == "https://www.heise.de/rss/heise-atom.xml" and cleaned[0].name == "heise"
    check cleaned[0].category == "Technik" and not cleaned[0].enabled
    check cleaned[1].name == "example.org" and cleaned[1].enabled
  test "saveFeeds writes what parseFeeds reads back":
    let dir = getTempDir() / "newsboard_feeds_test"
    createDir(dir)
    let path = dir / "feeds.json"
    let config = FeedsConfig(categories: @["Technik"], feeds: @[
      FeedDef(url: "https://a.example/rss", name: "A", category: "Technik", enabled: true),
      FeedDef(url: "https://b.example/rss", name: "B", category: "", enabled: false)])
    saveFeeds(config, path)
    let back = parseFeeds(readFile(path))
    check back.feeds == config.feeds and back.categories == @["Technik"]
    removeFile(path)

suite "colour scheme":
  test "resolvePalette follows the reader's choice; auto follows Windows; opacity overrides the alpha":
    let saved = gThemeMode
    gThemeMode = tmDark
    check resolvePalette().dark
    gThemeMode = tmLight
    check not resolvePalette().dark
    gThemeMode = tmAuto
    check resolvePalette().dark == systemUsesDark()
    check themeModeOf("dark") == tmDark and themeModeOf("light") == tmLight and themeModeOf("auto") == tmAuto and themeModeOf("x") == tmAuto
    check themeName(tmDark) == "dark" and themeName(tmLight) == "light" and themeName(tmAuto) == "auto"
    check resolvePalette().withOpacity(50).tintAlpha == 0.5'f32
    check resolvePalette().withOpacity(5).tintAlpha == 0.3'f32 and resolvePalette().withOpacity(500).tintAlpha == 1.0'f32
    gThemeMode = saved

suite "feed check message":
  test "feedCheckMessage: German reason for each result of fetcher.checkFeed":
    check feedCheckMessage("OK") == ""
    check feedCheckMessage("Not a valid feed") == "Kein gültiger RSS-/Atom-Feed an dieser Adresse."
    check feedCheckMessage("Connection failed") == "Keine Verbindung – Adresse oder Netzwerk prüfen."
    check feedCheckMessage("404 Not Found") == "Nicht gefunden (404)."
    check feedCheckMessage("500 Internal Server Error") == "Der Server antwortet mit 500."
    check feedCheckMessage("403 Forbidden").endsWith("403.")
    check feedCheckMessage("The operation timed out") == "Fehler: The operation timed out"
    check feedCheckMessage("") == "Der Feed konnte nicht geprüft werden."
