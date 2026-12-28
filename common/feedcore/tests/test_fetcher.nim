import unittest2
import std/[times, sequtils, strutils, tables, sets]
import feedcore/types
import feedcore/fetcher
import feedcore/identity

suite "fetcher.parsePublished":
  test "RFC 822 with weekday":
    check parsePublished("Mon, 02 Jan 2006 15:04:05 GMT") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "RFC 822 without weekday (numeric offset)":
    check parsePublished("02 Jan 2006 15:04:05 +0000") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "RFC 822 with numeric offset":
    check parsePublished("Mon, 02 Jan 2006 15:04:05 +0000") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "ISO 8601 with Z":
    check parsePublished("2006-01-02T15:04:05Z") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "ISO 8601 with numeric offset":
    check parsePublished("2006-01-02T15:04:05+00:00") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "plain space-separated date time":
    check parsePublished("2006-01-02 15:04:05") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

  test "empty string yields the epoch":
    check parsePublished("") == fromUnix(0)

  test "whitespace-only string yields the epoch":
    check parsePublished("   ") == fromUnix(0)

  test "garbage string yields the epoch instead of raising":
    check parsePublished("not a date at all") == fromUnix(0)

  test "surrounding whitespace is trimmed before parsing":
    check parsePublished("  2006-01-02T15:04:05Z  ") ==
      dateTime(2006, mJan, 2, 15, 04, 05, zone = utc()).toTime()

suite "fetcher.newestFirst":
  proc h(title: string, unixTime: int64): FeedItem =
    FeedItem(title: title, publishedTime: fromUnix(unixTime))

  test "sorts newest first":
    let items = @[h("old", 100), h("newest", 300), h("mid", 200)]
    let sorted = newestFirst(items, 0, 0)
    check sorted.mapIt(it.title) == @["newest", "mid", "old"]

  test "maxItems caps the result to the newest N":
    let items = @[h("a", 100), h("b", 300), h("c", 200)]
    let capped = newestFirst(items, 2, 0)
    check capped.len == 2
    check capped.mapIt(it.title) == @["b", "c"]

  test "maxItems of 0 means no cap":
    let items = @[h("a", 1), h("b", 2), h("c", 3)]
    check newestFirst(items, 0, 0).len == 3

  test "maxAgeSecs filters out items older than the cutoff":
    let now = getTime().toUnix()
    let items = @[
      h("fresh", now - 10),
      h("stale", now - 100_000),
    ]
    let filtered = newestFirst(items, 0, 60)
    check filtered.len == 1
    check filtered[0].title == "fresh"

  test "maxAgeSecs of 0 means no filtering regardless of age":
    let items = @[h("ancient", 1)]
    check newestFirst(items, 0, 0).len == 1

  test "empty input returns empty output":
    check newestFirst(@[], 5, 100).len == 0

suite "fetcher.parseFeedBody: RSS":
  test "valid RSS parses successfully":
    let body = """
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item>
            <title>Headline</title>
            <link>https://example.com/1</link>
            <description>Summary</description>
            <pubDate>Mon, 02 Jan 2006 15:04:05 GMT</pubDate>
          </item>
        </channel>
      </rss>
    """
    let r = parseFeedBody(body, 0, 0)
    check r.ok
    check r.error == ""
    check r.items.len == 1
    check r.items[0].title == "Headline"

  test "RSS missing required channel fields is rejected":
    let body = """
      <rss version="2.0">
        <channel>
          <title>Feed</title>
        </channel>
      </rss>
    """
    let r = parseFeedBody(body, 0, 0)
    check not r.ok
    check r.error.contains("malformed RSS")

  test "respects maxItems and maxAgeSecs via newestFirst":
    let body = """
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>A</title><pubDate>Mon, 02 Jan 2006 15:04:05 GMT</pubDate></item>
          <item><title>B</title><pubDate>Tue, 03 Jan 2006 15:04:05 GMT</pubDate></item>
          <item><title>C</title><pubDate>Wed, 04 Jan 2006 15:04:05 GMT</pubDate></item>
        </channel>
      </rss>
    """
    let r = parseFeedBody(body, 2, 0)
    check r.ok
    check r.items.len == 2
    check r.items.mapIt(it.title) == @["C", "B"]

suite "fetcher.parseFeedBody: Atom":
  test "valid Atom parses successfully":
    let body = """
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <link href="https://example.com/e"/>
          <summary>Summary</summary>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """
    let r = parseFeedBody(body, 0, 0)
    check r.ok
    check r.items.len == 1
    check r.items[0].title == "Entry"

  test "Atom missing required feed fields is rejected":
    let body = """
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Feed</title>
      </feed>
    """
    let r = parseFeedBody(body, 0, 0)
    check not r.ok
    check r.error.contains("malformed Atom")

suite "fetcher.parseFeedBody: malformed input":
  test "invalid XML is rejected with an error":
    let r = parseFeedBody("<not><valid", 0, 0)
    check not r.ok
    check r.error.contains("invalid XML")
    check r.items.len == 0

  test "unrecognized root element is rejected":
    let r = parseFeedBody("<somethingElse></somethingElse>", 0, 0)
    check not r.ok
    check r.error.contains("unrecognized feed format")

  test "empty body is rejected without raising":
    let r = parseFeedBody("", 0, 0)
    check not r.ok

suite "fetcher.preRepairXml":
  test "a bare & is escaped":
    check preRepairXml("Tom & Jerry") == "Tom &amp; Jerry"

  test "an already-escaped &amp; is left untouched, not double-escaped":
    check preRepairXml("Tom &amp; Jerry") == "Tom &amp; Jerry"

  test "&lt; &gt; &quot; &apos; are left untouched":
    check preRepairXml("&lt;&gt;&quot;&apos;") == "&lt;&gt;&quot;&apos;"

  test "a decimal numeric entity is left untouched":
    check preRepairXml("&#39;") == "&#39;"

  test "a hex numeric entity is left untouched":
    check preRepairXml("&#x2019;") == "&#x2019;"

  test "an & followed by non-entity text is escaped":
    check preRepairXml("Q&A") == "Q&amp;A"

  test "a trailing & with nothing after it is escaped":
    check preRepairXml("end&") == "end&amp;"

  test "a leading UTF-8 BOM is stripped":
    check preRepairXml("\xEF\xBB\xBF<rss/>") == "<rss/>"

  test "empty input stays empty":
    check preRepairXml("") == ""

  test "well-formed XML with no bare & is unchanged (besides BOM handling)":
    let xml = "<rss><item>ok</item></rss>"
    check preRepairXml(xml) == xml

suite "fetcher.isDue":
  test "a brand-new (never-checked) feed is due":
    check isDue(defaultFeedState(), getTime(), false, false)

  test "not yet due when nextEligibleCheck is in the future":
    let st = FeedState(nextEligibleCheck: getTime() + initDuration(hours = 1))
    check not isDue(st, getTime(), false, false)

  test "due once nextEligibleCheck has passed":
    let st = FeedState(nextEligibleCheck: getTime() - initDuration(seconds = 1))
    check isDue(st, getTime(), false, false)

  test "bypassSchedule forces due regardless of nextEligibleCheck":
    let st = FeedState(nextEligibleCheck: getTime() + initDuration(days = 1))
    check isDue(st, getTime(), true, false)

  test "a disabled feed is not due even if otherwise on schedule":
    let st = FeedState(disabled: true, nextEligibleCheck: getTime() - initDuration(seconds = 1))
    check not isDue(st, getTime(), false, false)

  test "bypassSchedule alone does not override disabled":
    let st = FeedState(disabled: true)
    check not isDue(st, getTime(), true, false)

  test "bypassDisabled retries a disabled feed":
    let st = FeedState(disabled: true, nextEligibleCheck: getTime() - initDuration(seconds = 1))
    check isDue(st, getTime(), false, true)

suite "fetcher.computeNextCheck":
  test "resets to exactly the base interval when consecutiveNoChangeCount is 0":
    let now = getTime()
    let st = FeedState(consecutiveNoChangeCount: 0)
    check computeNextCheck(st, 900, now) == now + initDuration(seconds = 900)

  test "grows geometrically with consecutiveNoChangeCount":
    let now = getTime()
    let st1 = FeedState(consecutiveNoChangeCount: 1)
    let st2 = FeedState(consecutiveNoChangeCount: 2)
    let next1 = computeNextCheck(st1, 900, now)
    let next2 = computeNextCheck(st2, 900, now)
    check next1 > now + initDuration(seconds = 900)
    check next2 > next1

  test "growth is capped at one day by default":
    let now = getTime()
    let st = FeedState(consecutiveNoChangeCount: 100)
    let next = computeNextCheck(st, 900, now)
    check next == now + initDuration(seconds = 86400)

suite "fetcher.computeErrorBackoffSec":
  test "no prior errors backs off to just the base interval":
    check computeErrorBackoffSec(FeedState(consecutiveErrorCount: 0), 900) == 900

  test "grows exponentially with consecutiveErrorCount":
    let s1 = computeErrorBackoffSec(FeedState(consecutiveErrorCount: 1), 900)
    let s2 = computeErrorBackoffSec(FeedState(consecutiveErrorCount: 2), 900)
    check s1 == 1800
    check s2 == 3600

  test "is capped at 6 hours":
    check computeErrorBackoffSec(FeedState(consecutiveErrorCount: 30), 900) == 6 * 3600

suite "fetcher.parseRetryAfter":
  test "delta-seconds form":
    check parseRetryAfter("120") == 120

  test "delta-seconds form with surrounding whitespace":
    check parseRetryAfter("  30  ") == 30

  test "empty header value is unparseable":
    check parseRetryAfter("") == -1

  test "garbage is unparseable":
    check parseRetryAfter("not a valid value") == -1

  test "an HTTP-date in the future yields a positive delta":
    let now = dateTime(2024, mJan, 1, 0, 0, 0, zone = utc()).toTime()
    let future = "Mon, 01 Jan 2024 00:05:00 GMT" # 5 minutes after `now`
    check parseRetryAfter(future, now) == 300

  test "an HTTP-date in the past clamps to 0 rather than going negative":
    let now = dateTime(2024, mJan, 1, 0, 5, 0, zone = utc()).toTime()
    let past = "Mon, 01 Jan 2024 00:00:00 GMT"
    check parseRetryAfter(past, now) == 0

suite "fetcher.buildConditionalHeaders":
  test "passes through the feed's stored etag/lastModified":
    let st = FeedState(etag: "\"abc\"", lastModified: "Wed, 01 Jan 2025 00:00:00 GMT")
    let (etag, lastMod) = buildConditionalHeaders(st)
    check etag == "\"abc\""
    check lastMod == "Wed, 01 Jan 2025 00:00:00 GMT"

  test "a Last-Modified in the future drops both validators, a slightly fast server clock does not":
    let now = dateTime(2026, mDec, 28, 0, 0, 0, zone = utc()).toTime()
    let future = "Sat, 16 Nov 2041 17:11:00 GMT"
    check buildConditionalHeaders(FeedState(etag: "\"" & future & "\"", lastModified: future), now) == (etag: "", lastModified: "")
    let soon = "Mon, 28 Dec 2026 01:00:00 GMT"
    check buildConditionalHeaders(FeedState(etag: "\"a\"", lastModified: soon), now) == (etag: "\"a\"", lastModified: soon)

  test "a never-checked feed has no conditional headers":
    let (etag, lastMod) = buildConditionalHeaders(defaultFeedState())
    check etag == ""
    check lastMod == ""

suite "fetcher.stampFeedUrl":
  test "sets feedUrl on every item":
    let items = @[FeedItem(title: "a"), FeedItem(title: "b")]
    let stamped = stampFeedUrl(items, "https://feed.example/rss")
    check stamped.mapIt(it.feedUrl) == @["https://feed.example/rss", "https://feed.example/rss"]
    check stamped.mapIt(it.title) == @["a", "b"] # other fields untouched

suite "fetcher.feedHasNewItems":
  test "true when an item's key isn't in seenKeys":
    let items = @[FeedItem(link: "https://example.com/new")]
    check feedHasNewItems(items, initHashSet[string]())

  test "false when every item's key is already in seenKeys":
    let h = FeedItem(link: "https://example.com/old")
    check not feedHasNewItems(@[h], toHashSet([itemKey(h)]))

  test "empty items is never new":
    check not feedHasNewItems(@[], initHashSet[string]())

suite "fetcher.mergeFetchResults":
  test "a fresh successful fetch updates the cache and passes through":
    var cache = initTable[string, seq[FeedItem]]()
    let fresh = @[FeedResult(url: "https://a.example/rss", ok: true,
                              items: @[FeedItem(title: "New")])]
    let merged = mergeFetchResults(@["https://a.example/rss"], fresh, cache)
    check merged.len == 1
    check merged[0].ok
    check merged[0].items[0].title == "New"
    check cache["https://a.example/rss"][0].title == "New"

  test "a 304 substitutes the cached items instead of showing empty":
    var cache = initTable[string, seq[FeedItem]]()
    cache["https://a.example/rss"] = @[FeedItem(title: "Cached")]
    let fresh = @[FeedResult(url: "https://a.example/rss", ok: true, notModified: true, items: @[])]
    let merged = mergeFetchResults(@["https://a.example/rss"], fresh, cache)
    check merged[0].ok
    check merged[0].items[0].title == "Cached"

  test "a feed skipped this cycle (absent from fresh) substitutes the cache":
    var cache = initTable[string, seq[FeedItem]]()
    cache["https://a.example/rss"] = @[FeedItem(title: "Cached")]
    let merged = mergeFetchResults(@["https://a.example/rss"], @[], cache)
    check merged.len == 1
    check merged[0].ok
    check merged[0].items[0].title == "Cached"

  test "an error with prior cached items still shows them, ok=true":
    var cache = initTable[string, seq[FeedItem]]()
    cache["https://a.example/rss"] = @[FeedItem(title: "Cached")]
    let fresh = @[FeedResult(url: "https://a.example/rss", ok: false, error: "HTTP 500")]
    let merged = mergeFetchResults(@["https://a.example/rss"], fresh, cache)
    check merged[0].ok
    check merged[0].items[0].title == "Cached"

  test "an error with no prior cache correctly reports failure":
    var cache = initTable[string, seq[FeedItem]]()
    let fresh = @[FeedResult(url: "https://a.example/rss", ok: false, error: "HTTP 500")]
    let merged = mergeFetchResults(@["https://a.example/rss"], fresh, cache)
    check not merged[0].ok
    check merged[0].items.len == 0

  test "always produces exactly one result per configured URL, in order":
    var cache = initTable[string, seq[FeedItem]]()
    let fresh = @[FeedResult(url: "https://b.example/rss", ok: true, items: @[FeedItem(title: "B")])]
    let merged = mergeFetchResults(@["https://a.example/rss", "https://b.example/rss"], fresh, cache)
    check merged.len == 2
    check merged[0].url == "https://a.example/rss"
    check merged[1].url == "https://b.example/rss"

suite "fetcher.withoutConditionalForUncached":
  test "clears validators only for feeds with nothing cached":
    var states = initTable[string, FeedState]()
    states["https://a.example/rss"] = FeedState(etag: "\"a1\"",
      lastModified: "Mon, 01 Jan 2024 00:00:00 GMT", lastStatus: 200)
    states["https://b.example/rss"] = FeedState(etag: "\"b1\"",
      lastModified: "Tue, 02 Jan 2024 00:00:00 GMT", lastStatus: 304)
    var cache = initTable[string, seq[FeedItem]]()
    cache["https://b.example/rss"] = @[FeedItem(title: "B")]
    let adjusted = withoutConditionalForUncached(states,
      @["https://a.example/rss", "https://b.example/rss"], cache)
    check adjusted["https://a.example/rss"].etag == ""
    check adjusted["https://a.example/rss"].lastModified == ""
    check adjusted["https://a.example/rss"].lastStatus == 200 # other fields untouched
    check adjusted["https://b.example/rss"].etag == "\"b1\""
    check adjusted["https://b.example/rss"].lastModified == "Tue, 02 Jan 2024 00:00:00 GMT"
    check states["https://a.example/rss"].etag == "\"a1\"" # the input is not modified

  test "feeds without any stored state are left out":
    let adjusted = withoutConditionalForUncached(initTable[string, FeedState](),
      @["https://new.example/rss"], initTable[string, seq[FeedItem]]())
    check adjusted.len == 0
