## Unit tests of the platform-neutral parts: query language, clustering, column lists, feed parsing helpers.
import std/[tables, strutils]
import unittest2
import types, engine, feeds

proc art(id, title: string, domain = "a.de", at = 1_000_000'i64, feed = ""): Article =
  Article(id: id, title: title, domain: domain, publishedAt: at, feedUrl: feed, publisher: domain)

suite "query":
  test "AND, OR, NOT, phrase, prefix":
    let a = art("1", "Open source Linux kernel released")
    check parseQuery("open linux").matches(a)
    check not parseQuery("open windows").matches(a)
    check parseQuery("windows | linux").matches(a)
    check not parseQuery("linux -kernel").matches(a)
    check parseQuery("\"source linux\"").matches(a)
    check parseQuery("kern").matches(a)          # prefix
    check not parseQuery("ker").matches(art("2", "Bad parker"))   # short words: whole word only... "ker" inside "parker"
  test "empty query matches everything":
    check parseQuery("").matches(art("1", "x"))

suite "tokens":
  test "stopwords and short words are dropped, duplicates removed":
    check tokens("Die Bahn und die Bahn über Kassel") == @["bahn", "kassel"]

suite "clustering":
  test "same story from two publishers forms one cluster with sources":
    var st: NewsRiverState
    let now = 2_000_000'i64
    for a in [art("1", "Bahn-Fahrplan 2027: Mehrere Baustellen sorgen für längere Fahrten", "hna.de", now - 600),
              art("2", "Bahn-Fahrplan 2027: Mehrere Baustellen sorgen für längere Fahrten ab Kassel", "tagesschau.de", now - 300),
              art("3", "Firefox Enterprise vorgestellt von Mozilla", "heise.de", now - 100)]:
      st.articles[a.id] = a
    recluster(st, now)
    check st.articles["1"].clusterId == st.articles["2"].clusterId
    check st.articles["3"].clusterId != st.articles["1"].clusterId
    check "tagesschau.de" in st.articles["1"].sources
    check st.articles["1"].importanceScore > st.articles["3"].importanceScore

suite "columns":
  test "feed group filters by source, topic by query, newest first":
    var st: NewsRiverState
    let now = 2_000_000'i64
    for a in [art("1", "Linux 7.0 erscheint", "a.de", now - 30, "f1"), art("2", "Wetter morgen", "b.de", now - 20, "f2"),
              art("3", "Mehr Linux Neuigkeiten", "b.de", now - 10, "f2")]:
      st.articles[a.id] = a
    recluster(st, now)
    st.columns = @[ColumnConfig(id: "c1", kind: ckFeedGroup, sources: @["f2"], minImportanceScore: 1),
                   ColumnConfig(id: "c2", kind: ckSmartSearch, filterQuery: "linux", minImportanceScore: 1)]
    for c in st.columns: st.views[c.id] = ColumnView(dirty: true)
    rebuildColumn(st, 0, now)
    rebuildColumn(st, 1, now)
    check st.views["c1"].items == @["3", "2"]
    check st.views["c2"].items == @["3", "1"]

suite "feeds":
  test "helpers":
    check hostOf("https://www.heise.de/rss/x.xml") == "heise.de"
    check fnv64("a") == fnv64("a")
    check fnv64("a") != fnv64("b")
    check truncate("äöüäöü", 3).len <= 4 + 3    # never cuts inside a UTF-8 sequence
  test "parseFeed reads RSS items":
    let rss = """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>https://x.de/</link>
      <item><title>Eins</title><link>https://x.de/1</link><description>Text</description><pubDate>Mon, 13 Oct 2026 10:00:00 GMT</pubDate></item></channel></rss>"""
    let p = parseFeed(rss, 2_000_000_000)
    check p.title == "T"
    check p.items.len == 1
    check p.items[0].url == "https://x.de/1"
    check p.items[0].domain == "x.de"
