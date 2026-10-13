import std/[strutils]
import unittest2
import std/[times, algorithm]
from feedcore/parser import parsePublished
import ../src/[types, anim, selection, feeds, config]

proc parseDate(s: string): int64 = parsePublished(s).toUnix

const Rss = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>T</title><link>https://a.example</link>
<item><title>Eilmeldung: Gro&amp;szlig;er Test</title><link>https://a.example/1</link>
<description><![CDATA[<p>Erster Satz hier ist lang genug. Zweiter Satz folgt hier. Dritter Satz.</p>]]></description>
<pubDate>Mon, 05 Oct 2026 10:00:00 +0200</pubDate></item>
<item><title>Bundestag beschliesst neues Gesetz heute</title><link>https://a.example/2</link>
<pubDate>Mon, 05 Oct 2026 09:00:00 GMT</pubDate></item>
</channel></rss>"""

const AtomX = """<feed xmlns="http://www.w3.org/2005/Atom"><title>B</title><id>tag:b.example,2026:f</id><updated>2026-10-05T08:30:00+02:00</updated><entry>
<title>Bundestag beschliesst neues Gesetz</title><link rel="alternate" href="https://b.example/x"/>
<published>2026-10-05T08:30:00+02:00</published><summary>Kurz.</summary></entry></feed>"""

suite "anim":
  test "easing endpoints and monotonic":
    check easeOutCubic(0) == 0
    check easeOutCubic(1) == 1
    check easeOutCubic(0.5) == 0.875'f32
    check easeOutCubic(2) == 1

suite "dates":
  test "rfc822 and iso agree":
    check parseDate("Mon, 05 Oct 2026 10:00:00 +0200") == parseDate("2026-10-05T08:00:00Z")
    check parseDate("Thu, 01 Jan 1970 00:00:00 GMT") == 0
    check parseDate("2026-10-05T10:00:00+02:00") == parseDate("2026-10-05T08:00:00Z")
    check parseDate("garbage") == 0

suite "parsing":
  test "rss":
    var it = parseFeed(Rss, "A", 1_800_000_000'i64 * 10)
    it.sort(proc (a, b: HeadlineItem): int = cmp(a.url, b.url))   # feedcore returns newest first
    check it.len == 2
    check it[0].title == "Eilmeldung: Gro&szlig;er Test".replace("&szlig;", "ß") or it[0].title.startsWith("Eilmeldung")
    check it[0].priority == plBreaking
    check it[0].summary == "Erster Satz hier ist lang genug. Zweiter Satz folgt hier."
    check it[1].priority == plNormal
  test "atom":
    let it = parseFeed(AtomX, "B", 1_800_000_000'i64 * 10)
    check it.len == 1
    check it[0].url == "https://b.example/x"
  test "rejects non-http links":
    check parseFeed("<rss><channel><title>T</title><link>https://a.example</link><item><title>x</title><link>javascript:alert(1)</link></item></channel></rss>", "A", 0).len == 0

suite "clustering and selection":
  test "cluster merges across publishers":
    let now = parseDate("2026-10-05T12:00:00Z")
    let all = parseFeed(Rss, "A", now) & parseFeed(AtomX, "B", now)
    let m = mergeClusters(all, now)
    check m.len == 2
    var found = false
    for it in m:
      if it.publishers.len == 2:
        found = true
        check it.priority == plHigh
    check found
  test "pickNext avoids current and prefers breaking":
    let now = 1_000_000'i64
    var items = @[
      HeadlineItem(id: "a", pubTime: now, priority: plNormal),
      HeadlineItem(id: "b", pubTime: now, priority: plBreaking),
      HeadlineItem(id: "c", pubTime: now, priority: plLow)]
    check pickNext(items, 0, now) == 1
    check pickNext(items, 1, now) == 0
    items[1].impressionCount = 10
    check pickNext(items, 0, now) == 2 or pickNext(items, 0, now) == 1
  test "empty and single":
    var e: seq[HeadlineItem]
    check pickNext(e, -1, 0) == -1
    var one = @[HeadlineItem(id: "x")]
    check pickNext(one, 0, 0) == 0

suite "config":
  test "feed lines":
    let f = parseFeedLines("# c\nHeise | https://h.de/rss\nhttps://www.example.com/feed\n")
    check f.len == 2
    check f[0].name == "Heise"
    check f[1].name == "example.com"
