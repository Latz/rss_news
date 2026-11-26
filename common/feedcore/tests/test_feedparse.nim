import unittest2
import std/[xmlparser, xmltree, streams, times, strutils]
import feedcore/feedparse

proc parse(xml: string): XmlNode =
  parseXML(newStringStream(xml))

suite "feedparse.textOf":
  test "nil node returns empty string":
    check textOf(nil) == ""

  test "plain text content":
    let doc = parse("<root>hello world</root>")
    check textOf(doc) == "hello world"

  test "CDATA content is included (the bug this module fixes)":
    let doc = parse("<root><![CDATA[<b>bold</b> & stuff]]></root>")
    check textOf(doc) == "<b>bold</b> & stuff"

  test "CDATA under 9 characters doesn't crash (feednim's slice bug)":
    let doc = parse("<root><![CDATA[hi]]></root>")
    check textOf(doc) == "hi"

  test "nested elements are concatenated":
    let doc = parse("<root>a<b>b</b>c</root>")
    check textOf(doc) == "abc"

  test "mixed text, CDATA, and nested elements":
    let doc = parse("<root>pre <em>mid</em>-<![CDATA[post]]></root>")
    check textOf(doc) == "pre mid-post"

  test "entities are decoded":
    let doc = parse("<root>Tom &amp; Jerry</root>")
    check textOf(doc) == "Tom & Jerry"

  test "empty element returns empty string":
    let doc = parse("<root></root>")
    check textOf(doc) == ""

suite "feedparse.parseRssHeadlines":
  test "basic RSS channel with one item":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Example Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item>
            <title>Headline One</title>
            <link>https://example.com/1</link>
            <description>Summary one</description>
            <pubDate>Mon, 01 Jan 2024 00:00:00 GMT</pubDate>
          </item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items.len == 1
    check items[0].title == "Headline One"
    check items[0].link == "https://example.com/1"
    check items[0].summary == "Summary one"
    check items[0].feedTitle == "Example Feed"
    check items[0].published == "Mon, 01 Jan 2024 00:00:00 GMT"

  test "CDATA-wrapped description is captured":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item>
            <title>H</title>
            <description><![CDATA[<p>rich text</p>]]></description>
          </item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items[0].summary == "rich text" # tags stripped by sanitizeToPlainText

  test "item without a link yields an empty link":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>No link</title></item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items[0].link == ""

  test "links that are not http(s) are dropped (they would reach ShellExecute)":
    let rss = parse("""
      <rss version="2.0"><channel><title>Feed</title>
        <item><title>a</title><link>file:///C:/Windows/System32/calc.exe</link></item>
        <item><title>b</title><link>ms-msdt:/id PCWDiagnostic</link></item>
        <item><title>c</title><link>HTTPS://example.com/ok</link></item>
      </channel></rss>
    """)
    let items = parseRssHeadlines(rss.child("channel"))
    check items[0].link == ""
    check items[1].link == ""
    check items[2].link == "HTTPS://example.com/ok"
    let atom = parse("""<feed><title>F</title><entry><title>x</title><link href="javascript:alert(1)"/></entry></feed>""")
    check parseAtomHeadlines(atom)[0].link == ""

  test "item without a pubDate yields an empty published":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>No date</title></item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items[0].published == ""

  test "multiple items preserve document order":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>First</title></item>
          <item><title>Second</title></item>
          <item><title>Third</title></item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items.len == 3
    check items[0].title == "First"
    check items[1].title == "Second"
    check items[2].title == "Third"

  test "channel with no items returns empty seq":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
        </channel>
      </rss>
    """)
    check parseRssHeadlines(doc.child("channel")).len == 0

  test "guid is captured":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>A</title><guid>urn:uuid:abc-123</guid></item>
        </channel>
      </rss>
    """)
    check parseRssHeadlines(doc.child("channel"))[0].guid == "urn:uuid:abc-123"

  test "guid with isPermaLink=false is still captured by its content, not the attribute":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>A</title><guid isPermaLink="false">non-url-id</guid></item>
        </channel>
      </rss>
    """)
    check parseRssHeadlines(doc.child("channel"))[0].guid == "non-url-id"

  test "missing guid yields an empty guid, not a crash":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>No guid</title></item>
        </channel>
      </rss>
    """)
    check parseRssHeadlines(doc.child("channel"))[0].guid == ""

  test "a <script> tag in the description is stripped from summary":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Feed</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item>
            <title>A</title>
            <description>Hello &lt;script&gt;alert(1)&lt;/script&gt; world</description>
          </item>
        </channel>
      </rss>
    """)
    check parseRssHeadlines(doc.child("channel"))[0].summary == "Hello world"

  test "every item is tagged with the channel's feed title":
    let doc = parse("""
      <rss version="2.0">
        <channel>
          <title>Shared Feed Title</title>
          <link>https://example.com</link>
          <description>desc</description>
          <item><title>A</title></item>
          <item><title>B</title></item>
        </channel>
      </rss>
    """)
    let items = parseRssHeadlines(doc.child("channel"))
    check items[0].feedTitle == "Shared Feed Title"
    check items[1].feedTitle == "Shared Feed Title"

suite "feedparse.parseAtomHeadlines":
  test "basic Atom feed with one entry":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry One</title>
          <link href="https://example.com/e1"/>
          <summary>Summary one</summary>
          <published>2024-01-01T00:00:00Z</published>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    let items = parseAtomHeadlines(doc)
    check items.len == 1
    check items[0].title == "Entry One"
    check items[0].link == "https://example.com/e1"
    check items[0].summary == "Summary one"
    check items[0].feedTitle == "Atom Feed"
    check items[0].published == "2024-01-01T00:00:00Z"

  test "falls back to <updated> when <published> is missing":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <link href="https://example.com/e"/>
          <summary>S</summary>
          <updated>2024-02-02T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    let items = parseAtomHeadlines(doc)
    check items[0].published == "2024-02-02T00:00:00Z"

  test "empty <published> also falls back to <updated>":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <link href="https://example.com/e"/>
          <summary>S</summary>
          <published></published>
          <updated>2024-03-03T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    let items = parseAtomHeadlines(doc)
    check items[0].published == "2024-03-03T00:00:00Z"

  test "entry without a link yields an empty link":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <summary>S</summary>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    check parseAtomHeadlines(doc)[0].link == ""

  test "CDATA-wrapped summary is captured":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <link href="https://example.com/e"/>
          <summary><![CDATA[<p>rich</p>]]></summary>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    check parseAtomHeadlines(doc)[0].summary == "rich" # tags stripped by sanitizeToPlainText

  test "id is captured":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <id>urn:example:entry-1</id>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    check parseAtomHeadlines(doc)[0].guid == "urn:example:entry-1"

  test "missing entry id yields an empty guid, not a crash":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry>
          <title>Entry</title>
          <updated>2024-01-01T00:00:00Z</updated>
        </entry>
      </feed>
    """)
    check parseAtomHeadlines(doc)[0].guid == ""

  test "multiple entries preserve document order":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom">
        <title>Atom Feed</title>
        <id>urn:example</id>
        <updated>2024-01-01T00:00:00Z</updated>
        <entry><title>First</title><updated>2024-01-01T00:00:00Z</updated></entry>
        <entry><title>Second</title><updated>2024-01-02T00:00:00Z</updated></entry>
      </feed>
    """)
    let items = parseAtomHeadlines(doc)
    check items.len == 2
    check items[0].title == "First"
    check items[1].title == "Second"

suite "geo and categories":
  test "georss:point and category text in RSS":
    let doc = parse("""
      <rss version="2.0" xmlns:georss="http://www.georss.org/georss"><channel><title>T</title><link>l</link><description>d</description>
        <item><title>A</title><link>https://x/1</link>
          <georss:point>51.34 9.47</georss:point><category>Politik</category><category><![CDATA[Blaulicht]]></category><category></category></item>
        <item><title>B</title><link>https://x/2</link><georss:point>95 9</georss:point></item>
        <item><title>C</title><link>https://x/3</link><geo:lat xmlns:geo="g">48,5</geo:lat><geo:long xmlns:geo="g">11.0</geo:long></item>
      </channel></rss>""")
    let items = parseRssHeadlines(doc.child("channel"))
    check items[0].hasGeo and items[0].geoLat == 51.34 and items[0].geoLon == 9.47
    check items[0].categories == @["Politik", "Blaulicht"]
    check not items[1].hasGeo                       # latitude out of range
    check items[2].hasGeo and items[2].geoLat == 48.5 and items[2].geoLon == 11.0
  test "Atom category term and georss":
    let doc = parse("""
      <feed xmlns="http://www.w3.org/2005/Atom" xmlns:georss="g"><title>T</title><id>i</id><updated>2024-01-01T00:00:00Z</updated>
        <entry><title>E</title><updated>2024-01-01T00:00:00Z</updated><category term="Verkehr"/><georss:point>1 2</georss:point></entry>
      </feed>""")
    let items = parseAtomHeadlines(doc)
    check items[0].categories == @["Verkehr"] and items[0].hasGeo and items[0].geoLon == 2.0

suite "RSS 1.0 (rdf)":
  test "items next to the channel, dc:date as the date":
    let doc = parse("""
      <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
        <channel><title>RDF Feed</title><link>l</link><description>d</description></channel>
        <item><title>One</title><link>https://x/1</link><dc:date>2024-01-01T10:00:00+01:00</dc:date></item>
      </rdf:RDF>""")
    let items = parseRssHeadlines(doc.child("channel"), doc)
    check items.len == 1 and items[0].title == "One" and items[0].feedTitle == "RDF Feed"
    check items[0].published == "2024-01-01T10:00:00+01:00"

import feedcore/parser as standalone
import feedcore/identity

suite "standalone parseFeed with RDF and geo":
  test "rdf:RDF feed end to end":
    let xml = """<?xml version="1.0"?><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <channel><title>HNA</title><link>l</link><description>d</description></channel>
      <item><title>Eins</title><link>https://x/1</link><dc:date>2024-01-01T10:00:00+01:00</dc:date></item></rdf:RDF>"""
    let parsed = standalone.parseFeed(xml, feedUrl = "https://x/feed")
    check parsed.ok and parsed.items.len == 1 and parsed.items[0].feedUrl == "https://x/feed"
    check parsed.items[0].publishedTime.toUnix == 1704099600

suite "untitled items":
  test "title falls back to the publish date, else the fetch time":
    let xml = """<rss><channel><title>T</title><link>l</link>
      <item><link>https://x/1</link><pubDate>Tue, 03 Jun 2025 10:30:00 +0200</pubDate></item>
      <item><title> </title><link>https://x/2</link></item></channel></rss>"""
    let parsed = standalone.parseFeed(xml, feedUrl = "https://x/feed")
    check parsed.items.len == 2
    for item in parsed.items:
      if item.publishedTime.toUnix > 0: check item.title == "2025-06-03 08:30"
      else: check item.title == getTime().local.format("yyyy-MM-dd HH:mm") or item.title.len == 16

suite "untitled items: stable key":
  test "no guid, no link, no title: the key is the same on every fetch":
    let xml = """<rss><channel><title>T</title><link>l</link><item><description>same</description></item></channel></rss>"""
    let first = standalone.parseFeed(xml, feedUrl = "https://x/feed").items[0]
    let second = standalone.parseFeed(xml, feedUrl = "https://x/feed").items[0]
    check first.guid.len > 0 and first.title.len == 16
    check itemKey(first) == itemKey(second)

suite "untitled items: more cases":
  const feedUrl = "https://x/feed"
  let fetchStamp = proc (): string = getTime().local.format("yyyy-MM-dd HH:mm")

  test "an existing title is kept, also when it is a date":
    let xml = """<rss><channel><title>T</title><link>l</link>
      <item><title>Hello</title><link>https://x/1</link><pubDate>Tue, 03 Jun 2025 10:30:00 +0200</pubDate></item>
      <item><title>2020-01-01 00:00</title><link>https://x/2</link></item></channel></rss>"""
    let items = standalone.parseFeed(xml, feedUrl = feedUrl).items
    check items[0].title == "Hello" and items[1].title == "2020-01-01 00:00"
    check items[0].guid == "" and items[1].guid == ""

  test "Atom entry without title: updated date, its id stays the guid":
    let xml = """<feed><title>T</title><id>urn:f</id><updated>2025-06-03T10:30:00+02:00</updated><entry><id>urn:1</id><link href="https://x/1"/>
      <updated>2025-06-03T10:30:00+02:00</updated></entry></feed>"""
    let item = standalone.parseFeed(xml, feedUrl = feedUrl).items[0]
    check item.title == "2025-06-03 08:30" and item.guid == "urn:1"

  test "JSON Feed item without title":
    let body = """{"version":"https://jsonfeed.org/version/1.1","title":"T","items":[
      {"id":"a","url":"https://x/1","date_published":"2025-06-03T10:30:00+02:00"}]}"""
    let items = standalone.parseFeed(body, feedUrl = feedUrl).items
    check items.len == 1 and items[0].title == "2025-06-03 08:30" and items[0].guid == "a"

  test "unparseable date: local fetch time, no untitled guid when a link exists":
    let xml = """<rss><channel><title>T</title><link>l</link>
      <item><link>https://x/1</link><pubDate>not a date</pubDate></item></channel></rss>"""
    let before = fetchStamp()
    let item = standalone.parseFeed(xml, feedUrl = feedUrl).items[0]
    check item.title in [before, fetchStamp()]
    check item.guid == ""

  test "guid and link missing: existing guid untouched, different content gives different keys":
    let one = """<rss><channel><title>T</title><link>l</link><item><description>one</description></item></channel></rss>"""
    let two = one.replace("one", "two")
    let withGuid = """<rss><channel><title>T</title><link>l</link><item><guid>g1</guid></item></channel></rss>"""
    check itemKey(standalone.parseFeed(one, feedUrl = feedUrl).items[0]) !=
          itemKey(standalone.parseFeed(two, feedUrl = feedUrl).items[0])
    check standalone.parseFeed(withGuid, feedUrl = feedUrl).items[0].guid == "g1"

  test "whitespace-only title counts as empty":
    let xml = """<rss><channel><title>T</title><link>l</link>
      <item><title>   </title><link>https://x/1</link><pubDate>Tue, 03 Jun 2025 10:30:00 +0200</pubDate></item></channel></rss>"""
    check standalone.parseFeed(xml, feedUrl = feedUrl).items[0].title == "2025-06-03 08:30"

suite "parsePublished tolerance":
  test "named zones, fractional seconds, missing seconds, date only":
    check parsePublished("Tue, 03 Jun 2025 10:30:00 CEST").toUnix == 1748939400
    check parsePublished("Tue, 03 Jun 2025 10:30:00 EST").toUnix == 1748964600
    check parsePublished("Tue, 03 Jun 2025 10:30 +0200").toUnix == 1748939400
    check parsePublished("2025-06-03T10:30:00.123+02:00").toUnix == 1748939400
    check parsePublished("2025-06-03T08:30:00").toUnix == 1748939400
    check parsePublished("2025-06-03").toUnix == 1748908800
    check parsePublished("not a date").toUnix == 0

suite "feedparse: article links (a headline without a link cannot be opened)":
  proc linksOf(itemLinkXml: string): seq[string] =
    let doc = parse("<rss version=\"2.0\"><channel><title>T</title><link>https://t/</link>" &
                    "<item><title>A</title>" & itemLinkXml & "</item></channel></rss>")
    for item in parseRssHeadlines(doc.child("channel")): result.add(item.link)

  test "plain <link>":
    check linksOf("<link>https://t/a</link>") == @["https://t/a"]

  test "<link> in CDATA (taz, Handelsblatt) is not lost":
    check linksOf("<link><![CDATA[https://taz.de/a/!1/]]></link>") == @["https://taz.de/a/!1/"]

  test "surrounding whitespace is trimmed, also around CDATA":
    check linksOf("<link>\n  https://t/a  \n</link>") == @["https://t/a"]
    check linksOf("<link>\n <![CDATA[https://t/a]]>\n</link>") == @["https://t/a"]

  test "entities in the link are decoded":
    check linksOf("<link>https://t/a?x=1&amp;y=2</link>") == @["https://t/a?x=1&y=2"]

  test "an item without <link> gets an empty link, no crash":
    check linksOf("") == @[""]

  test "Atom: link comes from href":
    let doc = parse("<feed><title>T</title><entry><title>A</title><link href=\"https://t/a\"/></entry></feed>")
    check parseAtomHeadlines(doc)[0].link == "https://t/a"

suite "feedparse author and html":
  test "RSS: dc:creator and raw content:encoded only with keepHtml":
    let doc = parse("""<rss><channel><title>T</title><link>https://t</link><item><title>A</title>
      <dc:creator>Jane</dc:creator><description>short</description>
      <content:encoded><![CDATA[<p>Hello <b>world</b></p>]]></content:encoded></item></channel></rss>""")
    let channel = doc.child("channel")
    check parseRssHeadlines(channel)[0].author == "Jane"
    check parseRssHeadlines(channel)[0].html == ""
    check parseRssHeadlines(channel, keepHtml = true)[0].html == "<p>Hello <b>world</b></p>"

  test "Atom: author/name, html falls back to summary":
    let doc = parse("""<feed><title>T</title><entry><title>A</title><author><name>Bob</name></author>
      <summary type="html">&lt;i&gt;x&lt;/i&gt;</summary></entry></feed>""")
    let item = parseAtomHeadlines(doc, keepHtml = true)[0]
    check item.author == "Bob"
    check item.html == "<i>x</i>"
