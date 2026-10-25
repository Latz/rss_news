## Tests for fetcher.nim's date parsing and per-feed sort/filter/cap logic.
## Uses `include` (not `import`) so the tests can reach parsePublished and
## newestFirst directly -- they're deliberately not exported, since nothing
## outside this module needs them, but that's exactly what needs covering.
## Pure logic only: no network access, nothing here calls fetchFeed/
## fetchAllAsync.

import std/[unittest, times]
include desktopticker/fetcher

suite "parsePublished":
  test "RFC822 with numeric offset":
    let expected = dateTime(2006, mJan, 2, 15, 4, 5, zone = utc()).toTime()
    check parsePublished("Mon, 02 Jan 2006 15:04:05 +0000") == expected

  test "RFC822 without weekday":
    let expected = dateTime(2006, mJan, 2, 15, 4, 5, zone = utc()).toTime()
    check parsePublished("02 Jan 2006 15:04:05 +0000") == expected

  test "RFC822 with literal GMT":
    let expected = dateTime(2006, mJan, 2, 15, 4, 5, zone = utc()).toTime()
    check parsePublished("Mon, 02 Jan 2006 15:04:05 GMT") == expected

  test "ISO8601 with Z":
    let expected = dateTime(2024, mOct, 2, 15, 0, 0, zone = utc()).toTime()
    check parsePublished("2024-10-02T15:00:00Z") == expected

  test "ISO8601 with numeric offset":
    let expected = dateTime(2024, mOct, 2, 15, 0, 0, zone = utc()).toTime()
    check parsePublished("2024-10-02T15:00:00+00:00") == expected

  test "unparseable string falls back to epoch":
    check parsePublished("not a date at all") == fromUnix(0)

  test "empty string falls back to epoch":
    check parsePublished("") == fromUnix(0)

  test "whitespace-only string falls back to epoch":
    check parsePublished("   ") == fromUnix(0)

suite "newestFirst":
  proc h(title: string, secondsAgo: int): Headline =
    Headline(title: title, publishedTime: getTime() - initDuration(seconds = secondsAgo))

  test "sorts newest first":
    let items = @[h("old", 300), h("newest", 0), h("mid", 150)]
    let sorted = newestFirst(items, 0, 0)
    check sorted[0].title == "newest"
    check sorted[1].title == "mid"
    check sorted[2].title == "old"

  test "maxItems caps to the newest N":
    let items = @[h("a", 0), h("b", 100), h("c", 200), h("d", 300)]
    let capped = newestFirst(items, 2, 0)
    check capped.len == 2
    check capped[0].title == "a"
    check capped[1].title == "b"

  test "maxItems 0 means unlimited":
    let items = @[h("a", 0), h("b", 100), h("c", 200)]
    check newestFirst(items, 0, 0).len == 3

  test "maxAgeSeconds drops items older than the cutoff":
    let items = @[h("fresh", 10), h("stale", 100_000)]
    let filtered = newestFirst(items, 0, 60)
    check filtered.len == 1
    check filtered[0].title == "fresh"

  test "maxAgeSeconds 0 means no age filtering":
    let items = @[h("fresh", 10), h("veryStale", 10_000_000)]
    check newestFirst(items, 0, 0).len == 2

  test "age filter and item cap combine":
    let items = @[h("a", 0), h("b", 10), h("stale", 100_000)]
    let result = newestFirst(items, 1, 60)
    check result.len == 1
    check result[0].title == "a"

const ValidRss = """
<?xml version="1.0"?>
<rss version="2.0">
  <channel>
    <title>Example Feed</title>
    <link>https://example.com</link>
    <description>An example feed</description>
    <item>
      <title>First Item</title>
      <link>https://example.com/1</link>
      <description>First item description</description>
      <pubDate>Mon, 02 Jan 2006 15:04:05 +0000</pubDate>
    </item>
    <item>
      <title>Second Item</title>
      <link>https://example.com/2</link>
      <description>Second item description</description>
      <pubDate>Tue, 03 Jan 2006 15:04:05 +0000</pubDate>
    </item>
  </channel>
</rss>
"""

const RssWithShortText = """
<?xml version="1.0"?>
<rss version="2.0">
  <channel>
    <title>Example Feed</title>
    <link>https://example.com</link>
    <description>An example feed</description>
    <item>
      <title>Live</title>
      <link>https://example.com/1</link>
      <description>Recap</description>
      <pubDate>Mon, 02 Jan 2006 15:04:05 +0000</pubDate>
    </item>
  </channel>
</rss>
"""

const RssMissingDescription = """
<?xml version="1.0"?>
<rss version="2.0">
  <channel>
    <title>Example Feed</title>
    <link>https://example.com</link>
    <item>
      <title>First Item</title>
      <link>https://example.com/1</link>
    </item>
  </channel>
</rss>
"""

const ValidAtom = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <id>urn:uuid:test-feed</id>
  <title>Example Atom Feed</title>
  <updated>2024-10-02T15:00:00Z</updated>
  <entry>
    <id>urn:uuid:entry-1</id>
    <title>Entry One</title>
    <link href="https://example.com/entry1"/>
    <updated>2024-10-02T15:00:00Z</updated>
    <summary>Summary one</summary>
  </entry>
</feed>
"""

const AtomWithCdataSummary = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <id>urn:uuid:test-feed</id>
  <title>Example Atom Feed</title>
  <updated>2024-10-02T15:00:00Z</updated>
  <entry>
    <id>urn:uuid:entry-1</id>
    <title type="html"><![CDATA[Entry One]]></title>
    <link href="https://example.com/entry1"/>
    <updated>2024-10-02T15:00:00Z</updated>
    <summary type="html"><![CDATA[Summary one with <b>markup</b>]]></summary>
  </entry>
</feed>
"""

const RssWithCdataDescription = """
<?xml version="1.0"?>
<rss version="2.0">
  <channel>
    <title>Example Feed</title>
    <link>https://example.com</link>
    <description>An example feed</description>
    <item>
      <title>First Item</title>
      <link>https://example.com/1</link>
      <description><![CDATA[First item description with <b>markup</b>]]></description>
      <pubDate>Mon, 02 Jan 2006 15:04:05 +0000</pubDate>
    </item>
  </channel>
</rss>
"""

const AtomMissingUpdated = """
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <id>urn:uuid:test-feed</id>
  <title>Example Atom Feed</title>
  <entry>
    <id>urn:uuid:entry-1</id>
    <title>Entry One</title>
  </entry>
</feed>
"""

suite "parseFeedBody":
  test "valid RSS parses successfully":
    let parsed = parseFeedBody(ValidRss, 0, 0)
    check parsed.ok
    check parsed.error == ""
    check parsed.items.len == 2
    check parsed.items[0].feedTitle == "Example Feed"
    check parsed.items[0].title in ["First Item", "Second Item"]

  test "valid Atom parses successfully":
    let parsed = parseFeedBody(ValidAtom, 0, 0)
    check parsed.ok
    check parsed.error == ""
    check parsed.items.len == 1
    check parsed.items[0].title == "Entry One"
    check parsed.items[0].link == "https://example.com/entry1"

  test "Atom summary wrapped in CDATA is extracted, not dropped":
    # Regression test for the actual reported bug: feednim's <summary>
    # extraction used stdlib innerText, which silently skips xnCData nodes
    # and returns "" for any CDATA-wrapped <summary> (e.g. heise's real
    # Atom feed) -- leaving Headline.summary empty and the ticker's hover
    # tooltip empty. feedparse.textOf includes xnCData, so this must round-trip.
    let parsed = parseFeedBody(AtomWithCdataSummary, 0, 0)
    check parsed.ok
    check parsed.items.len == 1
    check parsed.items[0].title == "Entry One"
    check parsed.items[0].summary == "Summary one with <b>markup</b>"

  test "RSS description wrapped in CDATA is extracted, not dropped":
    let parsed = parseFeedBody(RssWithCdataDescription, 0, 0)
    check parsed.ok
    check parsed.items.len == 1
    check parsed.items[0].summary == "First item description with <b>markup</b>"

  test "RSS missing required channel field is rejected before parsing runs":
    let parsed = parseFeedBody(RssMissingDescription, 0, 0)
    check not parsed.ok
    check parsed.error.contains("malformed RSS")
    check parsed.items.len == 0

  test "Atom missing required field is rejected before parsing runs":
    let parsed = parseFeedBody(AtomMissingUpdated, 0, 0)
    check not parsed.ok
    check parsed.error.contains("malformed Atom")
    check parsed.items.len == 0

  test "an item title/description under 9 chars parses fine":
    # Regression test: feednim's RSS text parser did an unchecked
    # content[0..8] slice while sniffing for a CDATA prefix, which raised
    # an IndexDefect (not a CatchableError) on any text shorter than 9
    # characters -- entirely plausible real headline text ("Live",
    # "Recap"). Our own feedparse.textOf extracts text by XmlNode kind
    # instead of slicing/prefix-sniffing the rendered string, so short text
    # parses like any other.
    let parsed = parseFeedBody(RssWithShortText, 0, 0)
    check parsed.ok
    check parsed.items.len == 1
    check parsed.items[0].title == "Live"
    check parsed.items[0].summary == "Recap"

  test "invalid XML is rejected":
    let parsed = parseFeedBody("<rss><channel not closed", 0, 0)
    check not parsed.ok
    check parsed.error.contains("invalid XML")

  test "well-formed XML that's neither RSS nor Atom is rejected":
    let parsed = parseFeedBody("<somethingElse><a/></somethingElse>", 0, 0)
    check not parsed.ok
    check parsed.error.contains("unrecognized feed format")

  test "maxItemsPerFeed is actually applied through parseFeedBody":
    let parsed = parseFeedBody(ValidRss, 1, 0)
    check parsed.ok
    check parsed.items.len == 1
    check parsed.items[0].title == "Second Item" # newer of the two
