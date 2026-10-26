## Unit tests for the pure logic (no window, no DirectWrite, no network):
##   nim c -r -p:src tests/test_units.nim
import std/[times, tables, strutils, sets]
import unittest2
from feedcore/parser import parsePublished
import model, feed, typo, hyphen, editor, scheduler, store

const Rss = """<?xml version="1.0"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/" xmlns:dc="http://purl.org/dc/elements/1.1/"
     xmlns:media="http://search.yahoo.com/mrss/">
<channel><title>Demo</title><link>https://example.org</link>
<item>
  <title><![CDATA[Erster &amp; Zweiter: "Kompromiss"]]></title>
  <link>https://example.org/a?utm_source=x#frag</link>
  <pubDate>Mon, 05 Oct 2026 07:12:00 +0200</pubDate>
  <dc:creator>Erika Muster</dc:creator>
  <category>Politik</category>
  <description>&lt;p&gt;Kurzfassung mit &lt;a href="x"&gt;Link&lt;/a&gt;, wie gesagt.&lt;/p&gt;</description>
  <content:encoded><![CDATA[<p>Absatz eins.</p><p>Absatz zwei mit <b>fett</b>.</p><img src="/img/pixel.gif" width="1"><img src="/img/foto.jpg" width="800">]]></content:encoded>
  <media:content url="https://example.org/media/hero.jpg" medium="image"/>
</item>
<item><title>Ohne Link</title></item>
</channel></rss>"""

const Atom = """<feed xmlns="http://www.w3.org/2005/Atom"><title>A</title><id>tag:example.org,2026:feed</id><updated>2026-10-05T07:12:00+02:00</updated>
<entry>
  <title>Atom Titel</title>
  <link rel="self" href="https://example.org/self"/>
  <link rel="alternate" href="https://example.org/atom-1"/>
  <updated>2026-10-05T07:12:00+02:00</updated>
  <author><name>Max</name></author>
  <summary>Zusammenfassung</summary>
</entry></feed>"""

proc dateOf(text: string): int64 = parsePublished(text).toUnix

suite "feed parsing":
  test "rss item fields":
    let items = parseFeed(Rss, "Demo")
    check items.len == 1                                   # item without link is dropped
    let item = items[0]
    check item.title == "Erster & Zweiter: \"Kompromiss\""
    check item.link == "https://example.org/a?utm_source=x#frag"
    check item.author == "Erika Muster"
    check item.category == "Politik"
    check item.teaser == "Kurzfassung mit Link, wie gesagt."  # inline <a> must not add a space before the comma
    check item.content == "Absatz eins.\n\nAbsatz zwei mit fett."
    check item.imageUrl == "https://example.org/media/hero.jpg"
    check item.published == dateTime(2026, mOct, 5, 5, 12, 0, zone = utc()).toTime.toUnix
  test "atom prefers rel=alternate":
    let items = parseFeed(Atom, "A")
    check items.len == 1
    check items[0].link == "https://example.org/atom-1"
    check items[0].author == "Max"
    check items[0].published == dateTime(2026, mOct, 5, 5, 12, 0, zone = utc()).toTime.toUnix
  test "dates":
    check dateOf("Tue, 06 Oct 2026 00:00:00 GMT") == dateTime(2026, mOct, 6, zone = utc()).toTime.toUnix
    check dateOf("2026-10-05T23:30:00Z") == dateTime(2026, mOct, 5, 23, 30, zone = utc()).toTime.toUnix
    check dateOf("2026-10-05T23:30:00.123-05:00") == dateTime(2026, mOct, 6, 4, 30, zone = utc()).toTime.toUnix
    check dateOf("garbage") == 0
  test "html to text":
    check htmlToText("<p>Eins &amp; zwei</p><p>Drei<br>vier</p>") == "Eins & zwei\n\nDrei vier"
    check htmlToText("<script>x()</script><style>p{}</style>Nur Text") == "Nur Text"
    check decodeEntities("&#8364; &#x41; &auml;") == "€ A ä"
  test "relative urls":
    check resolveUrl("https://a.org/x/y.html", "/img/z.jpg") == "https://a.org/img/z.jpg"
    check resolveUrl("https://a.org/x/y.html", "z.jpg") == "https://a.org/x/z.jpg"
    check resolveUrl("https://a.org/x/y.html", "//cdn.org/z.jpg") == "https://cdn.org/z.jpg"
  test "page extraction":
    let html = "<html><head><meta property=\"og:image\" content=\"/p.jpg\"></head><body><article>" &
               "<p>" & "Dies ist ein ausreichend langer Absatz im Artikel. ".repeat(3) & "</p>" &
               "<p>Kurz.</p><p>" & "Noch ein langer Absatz mit Inhalt für den Test. ".repeat(3) & "</p></article></body></html>"
    let page = extractPage(html, "https://a.org/n/1")
    check page.ogImage == "https://a.org/p.jpg"
    check page.text.count("\n\n") == 1

suite "typography":
  test "german quotes":
    check smartQuotes("Er sagte \"Hallo\" und ging.", true) == "Er sagte „Hallo“ und ging."
    check smartQuotes("He said \"hi\" - it's fine...", false) == "He said “hi” – it’s fine…"
  test "language guess":
    check looksGerman("Die Regierung hat das Gesetz mit einer Mehrheit beschlossen und nicht geändert")
    check not looksGerman("The government said that the law is final and will not change")
  test "feed boilerplate":
    check cleanText("Echter Absatz mit genug Text.\n\nRead full article\n\nComments") == "Echter Absatz mit genug Text."
    check cleanParagraph("Das ist der Teaser, der lang genug ist. mehr") == "Das ist der Teaser, der lang genug ist."
    check cleanParagraph("Der Beitrag Foo erschien zuerst auf Bar.") == ""

suite "hyphenation":
  test "round trip and breaks":
    for w in ["Durchschnitt", "Wissenschaftler", "Nobelpreisträger", "Krankheitsbildern", "Wagenknecht",
              "Planungssicherheit", "development", "Straße", "kurz"]:
      check hyphenate(w).replace("­", "") == w          # never alters the letters
    check hyphenate("Durchschnitt").contains("Durch­schnitt")
    check hyphenate("kurz") == "kurz"                       # short words untouched
    check hyphenate("Krankheitsbildern").contains("Krank­heits")
  test "punctuation and umlauts survive":
    let sample = "Über „Größenwahn“, Äpfel & Bücher: 42%!"
    check hyphenate(sample).replace("­", "") == sample

suite "editor":
  test "url normalisation":
    check normUrl("https://x.org/a/?utm_source=t&id=7#top") == "https://x.org/a?id=7"
    check normUrl("https://x.org/a/") == "https://x.org/a"
  test "same story from two feeds is merged, thin and old items dropped":
    let now = 1_800_000_000'i64
    var items: seq[RawItem]
    items.add RawItem(title: "Bundestag beschließt neues Klimagesetz nach langer Debatte", link: "https://a.org/1",
                      teaser: "Kurzer Text dazu, der lang genug ist um zu zählen.", publisher: "A", published: now - 3600, feedRank: 0, feedSize: 5)
    items.add RawItem(title: "Bundestag beschließt Klimagesetz nach langer Debatte", link: "https://b.org/9",
                      teaser: "Eine deutlich ausführlichere Darstellung desselben Ereignisses mit mehr Details und Hintergrund.",
                      publisher: "B", published: now - 1800, feedRank: 1, feedSize: 5)
    items.add RawItem(title: "Ganz anderes Thema im Sport heute", link: "https://a.org/2",
                      teaser: "Noch ein Text, der lang genug ist, um nicht gefiltert zu werden.", publisher: "A",
                      published: now - 100 * 3600, feedRank: 2, feedSize: 5)        # > 48 h old
    items.add RawItem(title: "Nur Überschrift", link: "https://a.org/3", teaser: "x", publisher: "A", published: now - 60)
    let clusters = cluster(items, initTable[string, int64](), now)
    check clusters.len == 1
    check clusters[0].size == 2
    check clusters[0].item.publisher == "B"                          # the more substantial telling wins
  test "roles: one lead, long reads become features, the rest briefs":
    var arts: seq[Article]
    for i in 0 ..< 14:
      arts.add Article(id: "a" & $i, title: "T" & $i, teaser: "x".repeat(250),
                       fullContent: "y".repeat(if i in [4, 6]: 3000 else: (if i < 9: 900 else: 100)),
                       imageUrl: (if i == 0: "https://i/1.jpg" else: ""))
    let (order, table) = assignRoles(arts, 22)
    check order.len == 14
    check table[order[0]].role == roleLeadStory
    var feats = 0
    var leads = 0
    for id in order:
      if table[id].role == roleFeature: inc feats
      if table[id].role == roleLeadStory: inc leads
    check feats == 2
    check leads == 1
    check table["a13"].role == roleBrief

suite "scheduler":
  var s = defaultSettings()
  proc at(h, m: int): int64 = dateTime(2026, mOct, 5, h, m, 0, zone = local()).toTime.toUnix
  test "catch up on the missing morning edition":
    let editionPlan = plan(at(9, 0), s, @[])
    check editionPlan.generate.len >= 1
    check editionPlan.generate[0].id == "2026-10-05-morning"
    check editionPlan.currentId == ""
  test "pre-print inside the lead window, deliver at publication time":
    let have = @["2026-10-05-morning"]
    let early = plan(at(17, 50), s, have)                      # 10 min before 18:00, lead is 15
    check early.generate.len == 1 and early.generate[0].id == "2026-10-05-evening"
    check early.currentId == "2026-10-05-morning"              # evening not yet published
    let before = plan(at(17, 30), s, have)
    check before.generate.len == 0
    check before.nextWake == at(17, 45)                        # 18:00 minus 15 minutes
    let after = plan(at(18, 1), s, @["2026-10-05-evening", "2026-10-05-morning"])
    check after.currentId == "2026-10-05-evening"
    check after.generate.len == 0
  test "stored but unpublished edition wakes at publication":
    let editionPlan = plan(at(17, 50), s, @["2026-10-05-evening", "2026-10-05-morning"])
    check editionPlan.generate.len == 0
    check editionPlan.nextWake == at(18, 0)
  test "publish times, specials and next-edition text":
    check publishAtOf("2026-10-05-morning", s) == at(7, 0)
    check publishAtOf("2026-10-05-1432-special", s) == at(14, 32)
    check nextPublishText(at(19, 0), s) == "morgen um 07:00 Uhr"
    check nextPublishText(at(8, 0), s) == "heute um 18:00 Uhr"
  test "custom times from settings":
    s.morningTime = "06:30"
    check publishAtOf("2026-10-05-morning", s) == at(6, 30)
    s.morningTime = "bogus"
    check publishAtOf("2026-10-05-morning", s) == at(7, 0)     # falls back to the default
