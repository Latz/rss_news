import std/[os, strutils]
import unittest2
import store, fulltext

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

  test "main, then body, when there is no article":
    check "paragraph" in extractText("<body><main><p>" & Para & Para & Para & "</p></main><aside>side</aside></body>", "")
    check "side" notin extractText("<body><p>" & Para & Para & Para & "</p><aside>side</aside></body>", "")

  test "link lists are dropped":
    let links = "<ul><li><a href=1>First related story headline</a></li><li><a href=2>Second related story headline</a></li></ul>"
    let t = extractText("<article><p>" & Para & Para & Para & "</p>" & links & "</article>", "")
    check "related" notin t and "paragraph" in t

  test "latin-1 page from meta charset":
    let t = extractText("<html><head><meta charset=\"iso-8859-1\"></head><body><p>Gr\xFC\xDFe " & Para & Para & Para & "</p></body></html>", "text/html")
    check "Grüße" in t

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
