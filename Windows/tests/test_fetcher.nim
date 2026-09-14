import std/[unittest, times, sequtils, strutils]
import desktopticker/model
import desktopticker/fetcher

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
  proc h(title: string, unixTime: int64): Headline =
    Headline(title: title, publishedTime: fromUnix(unixTime))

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
