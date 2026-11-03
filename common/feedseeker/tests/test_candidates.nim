## The candidate finders without network: <link> tiers, feed-like anchors, blind-search URLs, challenges, kinds.
import std/[tables, strutils, sequtils]
import unittest2
import feedseeker/[candidates, endpoints]

const Base = "https://example.com/blog/post"

suite "normalizeSite and resolve":
  test "a bare host gets https, the root loses its slash, a path stays":
    check normalizeSite("example.com") == "https://example.com"
    check normalizeSite(" https://example.com/ ") == "https://example.com"
    check normalizeSite("http://example.com/news/") == "http://example.com/news/"
    check normalizeSite("example.com:8080") == "https://example.com:8080"
    check normalizeSite("mailto:x@y.z") == "mailto:x@y.z" and normalizeSite("javascript:alert(1)") == "javascript:alert(1)"

  test "relative, protocol-relative and absolute hrefs; other schemes are dropped":
    check resolve("/feed", Base) == "https://example.com/feed"
    check resolve("rss.xml", Base) == "https://example.com/blog/rss.xml"
    check resolve("//cdn.example.com/a.xml", Base) == "https://cdn.example.com/a.xml"
    check resolve("https://other.org/x#top", Base) == "https://other.org/x"
    check resolve("mailto:a@b.c", Base) == "" and resolve("javascript:void(0)", Base) == "" and resolve("#top", Base) == ""

suite "meta links":
  test "three tiers, in order, without duplicates":
    let html = """<head>
      <link rel="alternate" href="/comments.xml" title="Comments">
      <link rel="alternate" type="text/x-rss" href="/other">
      <link rel="alternate" type="application/rss+xml" href="/feed/" title=" Main   feed ">
      <link rel="stylesheet" href="/style.css">
      <link rel="alternate" type="application/atom+xml" href="/feed/">
      <link rel="alternate" hreflang="de" href="/de/">
    </head>"""
    let found = metaCandidates(html, "https://example.com")
    check found.mapIt(it.url) == @["https://example.com/feed/", "https://example.com/other", "https://example.com/comments.xml"]
    check found[0].linkTitle == "Main feed"

  test "a page without feed links gives none":
    check metaCandidates("<html><link rel=icon href=/x.png></html>", Base).len == 0

suite "anchors":
  test "feed-like links on the own host or FeedBurner, by URL or by text":
    let html = """<body>
      <a href="/about">About</a>
      <a href="/rss">Subscribe</a>
      <a class="x" href="https://example.com/news">RSS</a>
      <a href="https://feeds.feedburner.com/example">our feed</a>
      <a href="https://other.org/feed">elsewhere</a>
      <a href="/wp-json/oembed/1.0/embed?url=x">embed</a>
      <abbr>not a link</abbr>
      Feed address: https://example.com/atom.xml.
    </body>"""
    let urls = anchorCandidates(html, "https://example.com").mapIt(it.url)
    check urls == @["https://example.com/rss", "https://example.com/news", "https://feeds.feedburner.com/example",
                    "https://example.com/atom.xml"]

  test "at most MaxAnchorCandidates":
    var html = ""
    for i in 0 ..< 80: html.add "<a href=\"/feed" & $i & "\">x</a>"
    check anchorCandidates(html, "https://example.com").len == MaxAnchorCandidates

suite "blind search":
  test "every path level up to the origin, with the mode's endpoints":
    let urls = blindCandidates("https://example.com/a/b/?x=1", smFast)
    check urls.len == Essential.len * 3
    check urls[0] == "https://example.com/a/b/" & Essential[0]
    check urls[Essential.len] == "https://example.com/a/" & Essential[0]
    check urls[^1] == "https://example.com/" & Essential[^1]
    check blindCandidates("https://example.com", smStandard).len == Essential.len + Standard.len
    check blindCandidates("https://example.com", smFull).len == Essential.len + Standard.len + Comprehensive.len

  test "limits: no URL above MaxUrlLength, nothing for a non-http address":
    let long = "https://example.com/" & "a".repeat(MaxUrlLength - 30)
    check blindCandidates(long, smFull).allIt(it.len <= MaxUrlLength)
    check blindCandidates("ftp://example.com", smFast).len == 0

suite "checks":
  test "oEmbed endpoints":
    check isOEmbed("https://x.org/wp-json/oembed/1.0/embed") and isOEmbed("https://x.org/oembed?url=y")
    check not isOEmbed("https://x.org/feed")

  test "bot-protection pages":
    check isChallenge({"cf-mitigated": "challenge"}.toTable, "")
    check isChallenge({"x-amzn-waf-action": "captcha"}.toTable, "")
    check isChallenge(initTable[string, string](), """<div id="challenge-error-text">Enable JavaScript</div>""")
    check isChallenge(initTable[string, string](), "<title>Vercel Security Checkpoint</title>")
    check not isChallenge(initTable[string, string](), "<html>hello</html>")

  test "feed kinds":
    check feedKind("""<?xml version="1.0"?><rss version="2.0"><channel>""") == "rss"
    check feedKind("""<rdf:RDF xmlns:rdf="x"><channel>""") == "rss"
    check feedKind("""<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom">""") == "atom"
    check feedKind("""  {"version": "https://jsonfeed.org/version/1.1"}""") == "json"
    check feedKind("<html></html>") == ""
