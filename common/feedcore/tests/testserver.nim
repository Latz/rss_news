## A tiny HTTP server on 127.0.0.1 for the tests: serves canned responses per
## path (with ETag / conditional 304 support), records the User-Agent of the
## last request and per-path hit counts. One request per connection.

import std/[net, strutils, tables, locks, atomics]
import zippy

type Route* = object
  status*: int
  body*: string
  contentType*: string
  headers*: seq[(string, string)]   # extra response headers
  etag*: string                     # "" = none; a matching If-None-Match gets a 304

var
  gRoutes: Table[string, Route]
  gHits: Table[string, int]
  gLastUA: string
  gLock: Lock
  gListen: Socket
  gStop: Atomic[bool]
  gEvents: Channel[(string, string)]   # (path, user agent) per request, server thread -> test thread
  gThread: Thread[void]
  gRunning: bool

initLock(gLock)
gEvents.open()

proc drainEvents() =
  ## Folds the requests the server thread reported into gHits/gLastUA. The server thread must not
  ## store strings in those globals itself: they would live in its heap, which is gone once the
  ## thread has exited, and the next write (gHits.clear(), a new gLastUA) would free them there.
  ## Call with gLock held.
  while true:
    let ev = gEvents.tryRecv()
    if not ev.dataAvailable: break
    gHits[ev.msg[0]] = gHits.getOrDefault(ev.msg[0], 0) + 1
    gLastUA = ev.msg[1]

const
  Rss = """<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>Test Channel</title><link>http://x.example/</link><description>d</description>
<item><title>First item</title><link>http://x.example/1</link><guid>g1</guid><pubDate>Mon, 01 Jan 2024 10:00:00 GMT</pubDate><description>One</description></item>
<item><title>Second item</title><link>http://x.example/2</link><guid>g2</guid><pubDate>Mon, 01 Jan 2024 11:00:00 GMT</pubDate><description>Two</description></item>
</channel></rss>"""
  Atom = """<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom"><title>Atom Channel</title><subtitle>d</subtitle><link href="http://x.example/"/><id>feed1</id><updated>2024-01-01T10:00:00Z</updated>
<entry><title>Atom item</title><link href="http://x.example/a"/><id>a1</id><updated>2024-01-01T10:00:00Z</updated><summary>s</summary></entry>
</feed>"""

proc defaultRoutes*(): Table[string, Route] =
  ## /ok.rss /atom.xml /latin1.rss /gz.rss /etag.rss /redirect /bad.xml /500 /429 /empty.rss /ttl.rss /cc.rss /nocache.rss /huge.rss /moved /moved-twice; anything else is 404.
  result["/ok.rss"]   = Route(status: 200, body: Rss, contentType: "application/rss+xml")
  result["/atom.xml"] = Route(status: 200, body: Atom, contentType: "application/atom+xml")
  result["/latin1.rss"] = Route(status: 200, contentType: "application/rss+xml; charset=iso-8859-1",
    body: "<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><rss version=\"2.0\"><channel><title>Caf\xe9</title><link>http://x.example/</link><description>d</description>" &
          "<item><title>Sch\xf6ne Welt</title><link>http://x.example/l</link><guid>l1</guid><description>d</description></item></channel></rss>")
  result["/gz.rss"]   = Route(status: 200, body: compress(Rss, dataFormat = dfGzip),
                              contentType: "application/rss+xml", headers: @[("Content-Encoding", "gzip")])
  result["/etag.rss"] = Route(status: 200, body: Rss, contentType: "application/rss+xml", etag: "\"v1\"")
  result["/redirect"] = Route(status: 302, body: "", headers: @[("Location", "/ok.rss")])
  result["/bad.xml"]  = Route(status: 200, body: "<html><body>Not a feed</body></html>", contentType: "text/html")
  result["/500"]      = Route(status: 500, body: "boom")
  result["/429"]      = Route(status: 429, body: "slow down", headers: @[("Retry-After", "120")])
  result["/feed.json"] = Route(status: 200, contentType: "application/feed+json; charset=utf-8",
    body: "{\"version\":\"https://jsonfeed.org/version/1.1\",\"title\":\"JSON Channel\",\"items\":[" &
          "{\"id\":\"1\",\"url\":\"http://x.example/1\",\"title\":\"Sch\u00f6n\",\"content_text\":\"Text\",\"date_published\":\"2026-10-06T08:15:00Z\"}]}")
  result["/ttl.rss"]  = Route(status: 200, contentType: "application/rss+xml",
    body: Rss.replace("<link>http://x.example/</link>", "<link>http://x.example/</link><ttl>120</ttl>"))
  result["/cc.rss"]   = Route(status: 200, body: Rss, contentType: "application/rss+xml", etag: "\"cc\"",
                              headers: @[("Cache-Control", "public, max-age=3600")])
  result["/nocache.rss"] = Route(status: 200, body: Rss, contentType: "application/rss+xml",
                                 headers: @[("Cache-Control", "no-cache, max-age=3600")])
  result["/huge.rss"] = Route(status: 200, contentType: "application/rss+xml", body: repeat('a', 17 * 1024 * 1024))
  result["/moved"]    = Route(status: 301, body: "", headers: @[("Location", "/ok.rss")])
  result["/moved-twice"] = Route(status: 301, body: "", headers: @[("Location", "/redirect")])
  result["/403"]      = Route(status: 403, body: "no")
  result["/418"]      = Route(status: 418, body: "teapot")
  result["/410"]      = Route(status: 410, body: "gone")
  result["/retrydate"] = Route(status: 503, body: "later", headers: @[("Retry-After", "Wed, 21 Oct 2037 07:28:00 GMT")])
  result["/badetag.xml"] = Route(status: 200, body: "<html>broken</html>", contentType: "text/html", etag: "\"bad\"")
  result["/empty.rss"] = Route(status: 200, contentType: "application/rss+xml",
    body: "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Empty Channel</title><link>http://x.example/</link><description>d</description></channel></rss>")

proc reason(code: int): string =
  case code
  of 200: "OK"
  of 301: "Moved Permanently"
  of 302: "Found"
  of 304: "Not Modified"
  of 404: "Not Found"
  of 429: "Too Many Requests"
  of 500: "Internal Server Error"
  else: "Status"

proc handle(client: Socket) =
  var reqLine = ""
  try: client.readLine(reqLine, timeout = 3000)
  except CatchableError: return
  var ua, inm = ""
  while true:
    var line = ""
    try: client.readLine(line, timeout = 3000)
    except CatchableError: break
    if line.len == 0 or line == "\r\L": break
    let low = line.toLowerAscii()
    if low.startsWith("user-agent:"): ua = line[11 .. ^1].strip()
    elif low.startsWith("if-none-match:"): inm = line[14 .. ^1].strip()
  let parts = reqLine.split(' ')
  var path = if parts.len > 1: parts[1] else: "/"
  if path.toLowerAscii().startsWith("http"):            # absolute form: the request came through us as a proxy
    let afterScheme = path[path.find("://") + 3 .. ^1]
    let slash = afterScheme.find('/')
    path = if slash >= 0: afterScheme[slash .. ^1] else: "/"
  path = path.split('?')[0]
  var route = Route(status: 404, body: "not found")
  gEvents.send((path, ua))
  withLock gLock:
    if gRoutes.hasKey(path): route = gRoutes[path]
  var status = route.status
  var body = route.body
  if route.etag.len > 0 and inm == route.etag:
    status = 304; body = ""
  var resp = "HTTP/1.1 " & $status & " " & reason(status) & "\r\n"
  if route.contentType.len > 0: resp.add("Content-Type: " & route.contentType & "\r\n")
  if route.etag.len > 0: resp.add("ETag: " & route.etag & "\r\n")
  for (k, v) in route.headers: resp.add(k & ": " & v & "\r\n")
  resp.add("Content-Length: " & $body.len & "\r\nConnection: close\r\n\r\n")
  try:
    client.send(resp)
    if body.len > 0: client.send(body)
  except CatchableError: discard
  client.close()

proc serve() {.thread.} =
  {.cast(gcsafe).}:
    while not gStop.load():
      var client: Socket
      try: gListen.accept(client)
      except CatchableError: break
      if gStop.load(): client.close(); break
      handle(client)

proc startServer*(routes = defaultRoutes()): int =
  ## Starts the server thread; returns the port.
  if gRunning: return -1
  withLock gLock:
    drainEvents()
    gHits.clear()
  gRoutes = routes
  gStop.store(false)
  gListen = newSocket()
  gListen.setSockOpt(OptReuseAddr, true)
  gListen.bindAddr(Port(0), "127.0.0.1")
  gListen.listen()
  result = int(gListen.getLocalAddr()[1])
  createThread(gThread, serve)
  gRunning = true

proc stopServer*() =
  if not gRunning: return
  gStop.store(true)
  let port = gListen.getLocalAddr()[1]
  try:                                   # wake the blocking accept()
    let s = newSocket(); s.connect("127.0.0.1", port); s.close()
  except CatchableError: discard
  joinThread(gThread)
  gListen.close()
  gRunning = false

proc hits*(path: string): int =
  withLock gLock:
    drainEvents()
    result = gHits.getOrDefault(path, 0)

proc lastUserAgent*(): string =
  withLock gLock:
    drainEvents()
    result = gLastUA
