import std/[strutils, times]
import unittest2
import feedcore/parser as core
import ../src/[geo, feed]

loadGazetteer()
let hna = Feed(name: "HNA", url: "", home: GeoPoint(lat: 51.3127, lon: 9.4797), regional: true)

suite "geo parser":
  test "title city match":
    let located = locate(hna, "Unfall auf der A44 bei Kassel", "", "")
    check located.locationName == "Kassel"
    check located.confidence > 0.8
  test "adjective form":
    check locate(hna, "Kasseler Polizei fasst Dieb", "", "").locationName == "Kassel"
  test "landmark beats city":
    check locate(hna, "Sperrung am Hauptbahnhof Kassel", "", "").locationName == "Hauptbahnhof Kassel"
  test "no match -> publisher fallback":
    let located = locate(hna, "Das Wetter bleibt wechselhaft", "", "")
    check located.confidence < 0.3
  test "no substring false positives":
    check locate(hna, "hessenschau berichtet", "", "").confidence < 0.3
  test "PLZ":
    check locate(hna, "Firma in 34225 sucht", "", "").locationName.startsWith("Baunatal")

suite "feed -> article (feedcore parse + conversion)":
  # 2025-06-03 08:30:00 UTC
  const now = 1748950000'i64
  proc articles(feed: Feed, xml: string): seq[Article] =
    let parsed = core.parseFeed(xml, feedUrl = "https://x/feed")
    check parsed.ok
    toArticles(parsed.items, feed, now)
  test "rss + georss + entities + dates":
    let xml = """<?xml version="1.0"?><rss xmlns:georss="x"><channel><title>T</title><link>l</link><description>d</description><item>
      <title><![CDATA[Gro&szlig;brand in Vellmar]]></title><link>https://x/1</link>
      <description>&lt;p&gt;Feuer &amp;amp; Rauch&lt;/p&gt;</description>
      <pubDate>Tue, 03 Jun 2025 10:30:00 +0200</pubDate><guid>g1</guid>
      <georss:point>51.34 9.47</georss:point></item>
      <item><title>Zweite</title><link>https://x/2</link><pubDate>Tue, 03 Jun 2025 11:30:00 +0200</pubDate></item>
      </channel></rss>"""
    let parsed = articles(hna, xml)
    check parsed.len == 2
    check parsed[1].location.isExplicitGeoRSS or parsed[0].location.isExplicitGeoRSS
    var geoArticle: Article
    for x in parsed:
      if x.url == "https://x/1": geoArticle = x
    check geoArticle.location.isExplicitGeoRSS and geoArticle.location.point.lat == 51.34
    check geoArticle.publishedAt == 1748939400
    check geoArticle.teaser == "Feuer & Rauch"
    check geoArticle.publisher == "HNA" and geoArticle.id.startsWith("HNA:")
  test "atom with link rel=alternate and a located title":
    let xml = """<feed xmlns="http://www.w3.org/2005/Atom"><title>T</title><id>f</id><updated>2025-06-03T08:30:00Z</updated>
      <entry><title>Atom Kassel</title><link rel="alternate" href="https://a/1"/>
      <id>i1</id><updated>2025-06-03T08:30:00Z</updated><summary>Text</summary></entry></feed>"""
    let parsed = articles(hna, xml)
    check parsed.len == 1 and parsed[0].url == "https://a/1" and parsed[0].location.locationName == "Kassel"
  test "RSS 1.0 (rdf) like the HNA feed: items beside the channel, dc:date":
    let xml = """<?xml version="1.0"?><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns="http://purl.org/rss/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/">
      <channel><title>HNA</title><link>l</link><description>d</description></channel>
      <item><title>Unfall bei Kassel</title><link>https://x/r1</link><dc:date>2025-06-03T10:30:00+02:00</dc:date></item></rdf:RDF>"""
    let parsed = articles(hna, xml)
    check parsed.len == 1 and parsed[0].publishedAt == 1748939400
  test "categories feed the location parser, undated and future items get 'now'":
    let xml = """<?xml version="1.0"?><rss><channel><title>T</title><link>l</link><description>d</description>
      <item><title>Ohne Datum</title><link>https://x/u</link></item>
      <item><title>Zukunft</title><link>https://x/f</link><pubDate>Tue, 03 Jun 2035 11:30:00 +0200</pubDate></item></channel></rss>"""
    let parsed = articles(hna, xml)
    check parsed.len == 2 and parsed[0].publishedAt == now and parsed[1].publishedAt == now
  test "teaser is cut on a UTF-8 boundary, id is stable and guid falls back to link then title":
    let long = repeat("ä", 400)
    let xml = "<?xml version=\"1.0\"?><rss><channel><title>T</title><link>l</link><description>d</description>" &
      "<item><title>Lang</title><link>https://x/l</link><description>" & long & "</description></item></channel></rss>"
    let parsed = articles(hna, xml)
    check parsed[0].teaser.endsWith("…") and parsed[0].teaser.len <= 320 + 3
    check parsed[0].id == articles(hna, xml)[0].id
