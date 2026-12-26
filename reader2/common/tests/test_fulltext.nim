import std/[os, strutils]
import unittest2
import store/store, fulltext

const Para = "This is a real paragraph of the article with enough words to count as reading matter for the test. "

suite "extractText":
  test "article content only, navigation, footer and scripts dropped":
    let html = "<html><head><style>p{}</style></head><body><nav><a href=/>Home</a> <a href=/x>News</a></nav>" &
      "<article><h1>Title</h1><p>" & Para & "</p><script>alert('x')</script><p>" & Para & "&amp; more</p></article>" &
      "<footer>Copyright footer</footer></body></html>"
    let t = extractText(html, "text/html; charset=utf-8")
    check "Title" in t and "& more" in t
    check "Home" notin t and "Copyright" notin t and "alert" notin t and "p{}" notin t
    check t.count("\n\n") >= 2

  test "markdown-body (GitHub release) is the text, the interface texts around it are not":
    let html = "<body><main><div><p>Choose a tag to compare</p><p>Sorry, something went wrong.</p></div>" &
      "<div class=\"markdown-body entry-content\"><p>" & Para & "</p><div><p>" & Para & Para & "</p></div></div>" &
      "<p>Uh oh! There was an error while loading.</p></main></body>"
    let t = extractText(html, "")
    check "real paragraph" in t
    check "Choose a tag" notin t and "Sorry" notin t and "Uh oh" notin t

  test "main, then body, when there is no article":
    check "paragraph" in extractText("<body><main><p>" & Para & Para & Para & "</p></main><aside>side</aside></body>", "")
    check "side" notin extractText("<body><p>" & Para & Para & Para & "</p><aside>side</aside></body>", "")

  test "link lists are dropped":
    let links = "<ul><li><a href=1>First related story headline</a></li><li><a href=2>Second related story headline</a></li></ul>"
    let t = extractText("<article><p>" & Para & Para & Para & "</p>" & links & "</article>", "")
    check "related" notin t and "paragraph" in t

  test "link addresses: one per link mark, absolute, \"\" for mailto; dropped link lists add none":
    let list = "<ul><li><a href=1>First related story headline</a></li><li><a href=2>Second related story headline</a></li></ul>"
    var links: seq[string]
    let t = extractText("<article><p>" & Para & Para & "<a href=\"/a?x=1&amp;y=2\">one</a> <a href=\"mailto:a@b.c\">mail</a></p>" & list &
                        "<p>" & Para & "<a href='https://o.example/z'>two</a></p></article>", "", "https://x.example/s/1", @[], links)
    check t.count(LinkOn) == 3 and "related" notin t
    check links == @["https://x.example/a?x=1&y=2", "", "https://o.example/z"]

  test "latin-1 page from meta charset":
    let t = extractText("<html><head><meta charset=\"iso-8859-1\"></head><body><p>Gr\xFC\xDFe " & Para & Para & Para & "</p></body></html>", "text/html")
    check "Grüße" in t

  test "lists, quotes and rules keep their marks":
    let html = "<article><p>" & Para & "</p><ol><li>first item</li><li><p>second item</p><ul><li>nested</li></ul></li></ol>" &
      "<ul><li></li></ul><p>" & Para & "</p><hr><blockquote><p>quoted</p></blockquote><ul><li>dot</li></ul></article>"
    let t = extractText(html, "").split("\n\n")
    check t[1 .. 3] == @["1. first item", "2. second item", "  " & Bullet & "nested"]
    check not t[4].startsWith(Bullet)                     # an empty item's mark goes nowhere
    check t[5 .. 7] == @[Rule, QuoteMark & "quoted", Bullet & "dot"]

  test "bold, italic and underline become style marks; other tags and lookalikes do not":
    let html = "<article><p>" & Para & Para & "</p><p>a <b>b</b> <STRONG class=x>s</STRONG> <em>e</em> <i>i</i> <u>u</u> " &
      "<br2>x</br2> <bdi>d</bdi> 1 < 2</p><p><b></b></p></article>"
    let t = extractText(html, "").split("\n\n")
    check t.len == 2
    check t[1] == "a " & BoldOn & "b" & BoldOff & " " & BoldOn & "s" & BoldOff & " " & ItalicOn & "e" & ItalicOff & " " &
                  ItalicOn & "i" & ItalicOff & " " & UnderlineOn & "u" & UnderlineOff & " x d 1 < 2"
    check plainText(t[1]) == "a b s e i u x d 1 < 2"

  test "strike, code, links, headings and <pre>":
    let html = "<article><p>" & Para & Para & "</p><h2 id=x>Head <code>line</code></h2><p><del>old</del> " &
      "<a href=\"/x\">link</a> <kbd>K</kbd></p><pre class=\"code\"><code>\n  if a &lt; b:\n\t<span>x</span> = 1\n\n</code></pre>" &
      "<p>after</p></article>"
    let t = extractText(html, "").split("\n\n")
    check t[1] == $HeadingMark & "Head " & CodeOn & "line" & CodeOff
    check t[2] == StrikeOn & "old" & StrikeOff & " " & LinkOn & "link" & LinkOff & " " & CodeOn & "K" & CodeOff
    check t[3] == PreMark & "  if a < b:" & PreMark & "    x = 1"
    check t[4] == "after"                                  # the scan goes on after </pre>; no heading mark leaks
    check plainText(t[3]) == "  if a < b:\n    x = 1" and plainText(t[1]) == "Head line"

  test "too little text gives nothing":
    check extractText("<article><p>Please enable JavaScript.</p></article>", "") == ""

  test "nested same-name elements are dropped whole":
    let t = extractText("<body><aside>a<aside>b</aside>still aside</aside><p>" & Para & Para & Para & "</p></body>", "")
    check "still aside" notin t and "paragraph" in t

suite "cache":
  let path = getTempDir() / ("reader2_fulltext_" & $getCurrentProcessId() & ".db")
  defer:
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
  let db = openStore(path)
  defer: close(db)
  db.ensureCache(); db.ensureCache()   # twice: idempotent
  let feed = db.addFeed("https://a.example/rss")
  db.exec("INSERT INTO story (feed_id, guid_key, title) VALUES (" & $feed & ", 'g', 't')")
  let id = db.lastRowId()

  test "store, read back, empty marks a tried page, unknown story ignored":
    check not db.cachedText(id).found
    db.storeText(id, "")
    check db.cachedText(id) == (true, "")
    db.storeText(id, "text")
    check db.cachedText(id).text == "text"
    db.storeText(id + 99, "x")
    check not db.cachedText(id + 99).found

  test "forgetText drops one story's page, the others stay":
    db.exec("INSERT INTO story (feed_id, guid_key, title) VALUES (" & $feed & ", 'g2', 't2')")
    let other = db.lastRowId()
    db.storeText(id, "a"); db.storeText(other, "b")
    db.forgetText(id)
    check not db.cachedText(id).found and db.cachedText(other).text == "b"
    db.forgetText(other)

  test "images stored with the text, one per line; no row or a row from before images: not known":
    check not db.cachedImages(id + 99).known
    db.storeText(id, "text", @["https://a.example/1.jpg", "https://a.example/2.png"])
    check db.cachedImages(id) == (true, @["https://a.example/1.jpg", "https://a.example/2.png"])
    db.storeText(id, "text")
    check db.cachedImages(id) == (true, newSeq[string]())

  test "links stored with the text, one per line; none for a row without":
    db.storeText(id, "text", @[], @["https://a.example/1", "", "https://a.example/3"])
    check db.cachedLinks(id) == @["https://a.example/1", "", "https://a.example/3"]
    db.storeText(id, "text")
    check db.cachedLinks(id).len == 0 and db.cachedLinks(id + 99).len == 0

  test "share image: unknown until stored, \"\" remembered as none, unknown stories ignored":
    check not db.cachedShareImage(id).known
    db.storeShareImage(id, "")
    check db.cachedShareImage(id) == (true, "")
    db.storeShareImage(id, "https://a.example/share.jpg")
    check db.cachedShareImage(id) == (true, "https://a.example/share.jpg")
    db.storeShareImage(id + 99, "x")
    check not db.cachedShareImage(id + 99).known

  test "a cache from before images gets the column, its rows are not known":
    db.exec("DROP TABLE fulltext")
    db.exec("CREATE TABLE fulltext (story_id INTEGER PRIMARY KEY, text TEXT NOT NULL, images TEXT NOT NULL DEFAULT '')")
    db.exec("INSERT INTO fulltext (story_id, text) VALUES (" & $id & ", 'old')")
    db.ensureCache()
    check db.cachedText(id).text == "old" and not db.cachedImages(id).known
    db.storeText(id, "new", @["https://a.example/1.jpg"])
    check db.cachedImages(id) == (true, @["https://a.example/1.jpg"])

suite "pageImages":
  test "the article's pictures only; relative, lazy, trackers, svg and data handled; og:image and logos left out":
    let page = """<html><head><meta property="og:image" content="https://cdn.example/share.jpg"></head><body>
      <img src="/logo.png"><article><p>x</p>
      <img src="/a/one.jpg" alt="1"><img src="data:image/gif;base64,R0" data-src="two.webp">
      <img src="https://t.example/p.gif" width="1" height="1"><img src="/icon.svg">
      <IMG SRC='/three.png?w=800&amp;h=600'></article></body></html>"""
    check pageImages(page, "https://news.example/a/story.html") == @[
      "https://news.example/a/one.jpg", "https://news.example/a/two.webp", "https://news.example/three.png?w=800&h=600"]

  test "no article and no main: nothing":
    check pageImages("""<body><img src="/logo.png"></body>""", "https://x.example/").len == 0

  test "side parts of the article dropped: author box, ads, sharing, related, asides, noscript copies":
    let page = """<article><header class="article-header"><img src="/hero.jpg"></header>
      <figure class="wp-block-image"><img src="/body.jpg"></figure>
      <div class="author-mini-bio"><div class="inner"><img src="/author.jpg"></div></div>
      <div class="ad-wrapper is-sticky"><img src="/ad.jpg"></div>
      <section id="related_stories"><img src="/other.jpg"></section>
      <ul class="share-buttons"><li><img src="/fb.png"></li></ul>
      <aside><img src="/side.jpg"></aside><noscript><img src="/body-copy.jpg"></noscript>
      <div class="loading-header"><img src="/last.jpg"></div></article>"""
    check pageImages(page, "https://x.example/") == @["https://x.example/hero.jpg", "https://x.example/body.jpg",
      "https://x.example/last.jpg"]

  test "one picture in two sizes (query) is kept once; a query that names the picture is not dropped":
    let page = """<article><img src="https://c.example/p/lead.jpg?width=1200"><img src="https://c.example/p/lead.jpg?width=800">
      <img src="https://c.example/img.php?id=1"><img src="https://c.example/img.php?id=2"></article>"""
    check pageImages(page, "https://c.example/") == @["https://c.example/p/lead.jpg?width=1200",
      "https://c.example/img.php?id=1", "https://c.example/img.php?id=2"]

  test "Wix: the blurred 147 px placeholder becomes 1200 px, a transform of one media id is one picture":
    let media = "https://static.wixstatic.com/media/1815be_aa~mv2.jpg"
    let page = "<article><img src=\"" & media & "/v1/fill/w_980,h_641,al_c,q_85,enc_avif/1815be_aa~mv2.jpg\">" &
      "<img src=\"" & media & "/v1/fill/w_147,h_98,al_c,q_80,usm_0.66_1.00_0.01,blur_2,enc_avif,quality_auto/x~mv2.jpg\">" &
      "<img src=\"" & media & "/v1/fill/w_147,h_98,al_c,q_80,blur_2/y.jpg\"></article>"
    check pageImages(page, "https://w.example/") == @[media & "/v1/fill/w_980,h_641,al_c,q_85,enc_avif/1815be_aa~mv2.jpg"]
    let second = "<article><img src=\"" & media.replace("_aa", "_bb") & "/v1/fill/w_147,h_98,al_c,q_80,blur_2,enc_avif/x.jpg\"></article>"
    check pageImages(second, "https://w.example/") == @[media.replace("_aa", "_bb") & "/v1/fill/w_1200,h_800,al_c,q_85/x.jpg"]

  test "WordPress crops (-WxH, optional -digits) are one picture; similar names are not":
    let base = "https://cdn.arstechnica.net/wp-content/uploads/2026/10/"
    let page = "<article><img src=\"" & base & "Shot-4.17.03-PM-1152x648-1793391748.png\">" &
      "<img src=\"" & base & "Shot-4.17.03-PM-640x422.png\"><img src=\"" & base & "patrick2.jpg\">" &
      "<img src=\"" & base & "patrick3-1024x694.jpg\"><img src=\"" & base & "patrick3A-1024x585.jpg\">" &
      "<img src=\"" & base & "photo-2024.jpg\"><img src=\"" & base & "photo-2025.jpg\"></article>"
    check pageImages(page, "https://arstechnica.com/") == @[base & "Shot-4.17.03-PM-1152x648-1793391748.png",
      base & "patrick2.jpg", base & "patrick3-1024x694.jpg", base & "patrick3A-1024x585.jpg",
      base & "photo-2024.jpg", base & "photo-2025.jpg"]

  test "extractText puts each wanted picture where it stands, once; figures keep their picture, not the caption":
    let para = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore. "
    let page = "<article><p>" & para & "</p><figure><img src=\"/a-1024x600.jpg\"><figcaption>Caption</figcaption></figure>" &
      "<p>" & para & "</p><p><img src=\"/b.png\"> " & para & "</p><img src=\"/a-640x400.jpg\"><img src=\"/ad.jpg\"></article>"
    let wanted = @["https://x.example/a-1024x600.jpg", "https://x.example/b.png"]
    let text = extractText(page, "text/html; charset=utf-8", "https://x.example/s", wanted)
    check text == para.strip() & "\n\n" & ImageMarker & wanted[0] & "\n\n" & para.strip() & "\n\n" & para.strip() &
      "\n\n" & ImageMarker & wanted[1]
    check "Caption" notin text
    check extractText(page, "text/html; charset=utf-8").find(ImageMarker) < 0   # no pictures asked for: plain text

  test "at most MaxImages":
    var page = "<article>"
    for i in 1 .. 10: page.add "<img src=\"/" & $i & ".jpg\">"
    check pageImages(page & "</article>", "https://x.example/").len == MaxImages

suite "several articles":
  let cards = "<article><a href=1>Card one</a></article><article><a href=2>Card two</a></article>"

  test "the article with the most text is used, not the first one":
    let t = extractText("<body><article><p>Teaser only.</p></article><article><p>" & Para & Para & Para & "</p></article>" &
                        "<article><p>Another teaser.</p></article></body>", "")
    check "paragraph" in t and "Teaser" notin t and "Another" notin t

  test "a list of cards falls back to <main>, then <body>":
    check "paragraph" in extractText("<body>" & cards & "<main><p>" & Para & Para & Para & "</p></main></body>", "")
    check "paragraph" in extractText("<body>" & cards & "<p>" & Para & Para & Para & "</p></body>", "")
    check "Card one" notin extractText("<body>" & cards & "<main><p>" & Para & Para & Para & "</p></main></body>", "")

  test "a single short article is not replaced by the rest of the page":
    check extractText("<body><article><p>Please enable JavaScript.</p></article><p>" & Para & Para & Para & "</p></body>", "") == ""

  test "many cards and nothing else give nothing":
    check extractText("<body>" & cards & cards & "</body>", "") == ""

  test "nested articles count as one (comments inside the article stay in it)":
    let t = extractText("<body><article><p>" & Para & Para & Para & "</p><article><p>A comment.</p></article></article></body>", "")
    check "paragraph" in t

  test "pageImages takes the pictures of the biggest article":
    let imgs = pageImages("<body><article><img src=\"/card.jpg\"></article><article><p>" & Para & Para & "</p><img src=\"/real.jpg\"></article></body>",
                          "https://x.example/")
    check imgs == @["https://x.example/real.jpg"]

  test "table cells are separated, a heading that is all link stays":
    let t = plainText(extractText("<body><article><h3>5. <a href=\"/x\">Plugin name</a></h3><table><tr><th>A</th><th>B</th></tr><tr><td><a href=\"/y\">One</a></td><td>Two</td></tr></table><p>" &
                                  Para & Para & Para & "</p></article></body>", ""))
    check "5. Plugin name" in t
    check "A | B" in t
    check "One | Two" in t

  test "markup inside attribute values stays out of the text (Wikipedia data-mw)":
    let t = plainText(extractText("<body><article><p data-mw='{\"wt\":\"x<br/>{{Cite|a}}<ref>y</ref>\"}' title=\"a>b\">" &
                                  Para & "</p><script>if (a<b) x = '<p>';</script><p>" & Para & Para & "</p></article></body>", ""))
    check "Cite" notin t
    check "wt" notin t
    check "a>b" notin t
    check t.startsWith(Para.strip())
    check escapeAttrBrackets("<a href='x>y'>1 < 2</a><!-- <b c='>' -->") == "<a href='x&gt;y'>1 < 2</a><!-- <b c='>' -->"

  test "Wikipedia: footnote marks, edit links, boxes and an empty trailing heading go":
    let t = plainText(extractText("<body><main><div class=\"mw-parser-output\"><div id=\"siteSub\" class=\"noprint\">From Wikipedia</div>" &
                                  "<h2>Intro<span class=\"mw-editsection\">[edit]</span></h2><p>" & Para &
                                  "<sup class=\"reference\"><a href=\"#c1\">[1]</a></sup>" & Para & "</p><img class=\"x\" src=\"a.png\">" &
                                  "<table class=\"infobox vcard\"><tr><td>Born</td></tr></table><div class=\"navbox\">A | B</div>" &
                                  "<h2>References</h2><ol class=\"references\"><li>Ref one</li></ol></div></main></body>", ""))
    for gone in ["From Wikipedia", "[edit]", "[1]", "Born", "A | B", "References", "Ref one"]: check gone notin t
    check "Intro" in t
    check Para.strip() in t

  test "share links, an audio player and the date divider go (blog.google); the root keeps itself":
    let t = plainText(extractText("<body><article><h1>Title</h1><p>Dec 03</p><span class=\"hero-meta-divider\">|</span>" &
                                  "<div class=\"uni-social-share\"><a href=\"https://x.com/s\">x.com</a><a href=\"mailto:a@b\">Mail</a></div>" &
                                  "<hr><div class=\"audio-player-tts\"><audio><p>Your browser does not support the audio element.</p></audio>" &
                                  "<span>Listen to article</span></div><hr><p>" & Para & Para & "</p></article></body>", ""))
    for gone in ["x.com", "Mail", "|", "audio", "Listen"]: check gone notin t
    check t.count(Rule) == 1 and Para.strip() in t
    check Para.strip() in plainText(extractText("<body><div class=\"comment-body markdown-body\"><p>" & Para & Para & Para & "</p></div></body>", ""))

suite "preferPage":
  test "longer page wins; a flat feed text yields to a nearly as long page, one with paragraphs does not":
    check preferPage("short", "a longer page text")
    check preferPage(repeat("x", 100), repeat("y", 80))
    check not preferPage(repeat("x", 100) & "\n\n" & "z", repeat("y", 90))
    check not preferPage(repeat("x", 100), repeat("y", 50))
    check not preferPage("feed", "")
