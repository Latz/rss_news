import std/[strutils]
import unittest2
import ../src/net/feedparse
import ../src/model/types

const rss = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:content="http://purl.org/rss/1.0/modules/content/">
<channel><title>Example &amp; Co</title><link>https://example.org</link>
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
<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Blog</title><id>tag:a.org,2026:feed</id><updated>2026-10-06T08:46:00+02:00</updated>
<entry><title>Hello Atom</title>
 <link rel="self" href="https://a.org/self"/><link rel="alternate" href="https://a.org/post/1"/>
 <id>tag:a.org,2026:1</id><updated>2026-10-06T08:46:00+02:00</updated>
 <author><name>Bob</name></author>
 <content type="html">&lt;h2&gt;Title&lt;/h2&gt;&lt;p&gt;Body &amp;amp; more&lt;/p&gt;</content>
 <category term="dev"/></entry></feed>"""

suite "feeds":
  test "rss":
    let feed = parseFeed(rss)
    check feed.kind == "rss"
    check feed.title == "Example & Co"
    check feed.items.len == 2
    let item = feed.items[0]
    check item.title == "Release v2.2.8 & fixes"
    check item.guid == "abc-123"
    check item.author == "Jane Doe"
    check item.published == 1055210400   # 2003-06-10T02:00:00Z
    check item.itemType == fitReleaseNote
    check "[this](https://x.y/z)" in item.content
    check "```\necho \"hi\"\nlet x = 1\n```" in item.content
    check "- one\n- two" in item.content
    check feed.items[1].itemType == fitCVE
    check feed.items[1].guid == "https://e.org/b"
  test "atom":
    let feed = parseFeed(atom)
    check feed.kind == "atom"
    check feed.items.len == 1
    let item = feed.items[0]
    check item.link == "https://a.org/post/1"
    check item.author == "Bob"
    check item.published == 1791269160   # 2026-10-06T06:46:00Z
    check item.content.startsWith("## Title")
    check "Body & more" in item.content
    check item.category == "dev"
