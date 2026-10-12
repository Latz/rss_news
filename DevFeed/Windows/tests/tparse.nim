import std/[strutils]
import unittest2
import ../src/net/[xml, feedparse]
import ../src/model/types

const rss = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:content="http://purl.org/rss/1.0/modules/content/">
<channel><title>Example &amp; Co</title>
<item>
  <title>Release v2.2.8 &amp; fixes</title>
  <link>https://example.org/releases/2.2.8</link>
  <guid isPermaLink="false">abc-123</guid>
  <dc:creator>Jane Doe</dc:creator>
  <pubDate>Tue, 10 Jun 2003 04:00:00 +0200</pubDate>
  <category>nim</category>
  <description><![CDATA[<p>Hello <b>world</b>, see <a href="https://x.y/z">this</a>.</p><pre><code>echo &quot;hi&quot;
let x = 1</code></pre><ul><li>one</li><li>two</li></ul>]]></description>
</item>
<item><title>CVE-2026-1234: overflow</title><link>https://e.org/b</link></item>
</channel></rss>"""

const atom = """<?xml version="1.0"?>
<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Blog</title>
<entry><title>Hello Atom</title>
 <link rel="self" href="https://a.org/self"/><link rel="alternate" href="https://a.org/post/1"/>
 <id>tag:a.org,2026:1</id><updated>2026-10-06T08:46:00+02:00</updated>
 <author><name>Bob</name></author>
 <content type="html">&lt;h2&gt;Title&lt;/h2&gt;&lt;p&gt;Body &amp;amp; more&lt;/p&gt;</content>
 <category term="dev"/></entry></feed>"""

suite "xml":
  test "entities and cdata":
    let r = parseXml("<a x='1&amp;2'>t&lt;<![CDATA[<raw>]]></a>")
    check r.kids[0].attr("x") == "1&2"
    check r.kids[0].text == "t<<raw>"
  test "tolerates unclosed tags":
    let r = parseXml("<a><b>one<c>two</a>")
    check r.kids[0].name == "a"

suite "feeds":
  test "rss":
    let f = parseFeed(rss)
    check f.kind == "rss"
    check f.title == "Example & Co"
    check f.items.len == 2
    let it = f.items[0]
    check it.title == "Release v2.2.8 & fixes"
    check it.guid == "abc-123"
    check it.author == "Jane Doe"
    check it.published == 1055210400   # 2003-06-10T02:00:00Z
    check it.itemType == fitReleaseNote
    check "[this](https://x.y/z)" in it.content
    check "```\necho \"hi\"\nlet x = 1\n```" in it.content
    check "- one\n- two" in it.content
    check f.items[1].itemType == fitCVE
    check f.items[1].guid == "https://e.org/b"
  test "atom":
    let f = parseFeed(atom)
    check f.kind == "atom"
    check f.items.len == 1
    let it = f.items[0]
    check it.link == "https://a.org/post/1"
    check it.author == "Bob"
    check it.published == 1791269160   # 2026-10-06T06:46:00Z
    check it.content.startsWith("## Title")
    check "Body & more" in it.content
    check it.category == "dev"
  test "dates":
    check parseDate("2026-10-06T08:46:00Z") == 1791276360
    check parseDate("Mon, 02 Jan 2006 15:04:05 GMT") == 1136214245
    check parseDate("garbage") == 0
