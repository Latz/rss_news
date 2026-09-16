import std/[unittest, xmlparser, xmltree, streams]
import midashigawa/fetcher/feedparse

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
