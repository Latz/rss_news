## End-to-end tests of httpGet/httpRequest against a throw-away HTTP server on 127.0.0.1
## (redirect handling, 304, compression, truncated bodies, the named-proxy path).
import std/[net, nativesockets, locks, strutils, tables]
import unittest2
import zippy
import winhttp_backend

type Route = object
  response: string ## the raw bytes to send back
  closeEarly: bool ## drop the connection right after sending `response`

var
  routes: Table[string, Route]
  serverStop: bool
  seenPaths: seq[string] ## request targets exactly as received (absolute-form through a proxy)
  seenLock: Lock

proc crlf(lines: varargs[string]): string = lines.join("\r\n") & "\r\n\r\n"

proc reply(status: string, headers: openArray[string] = [], body = ""): string =
  var lines = @[status, "Connection: close", "Content-Length: " & $body.len]
  for h in headers: lines.add h
  crlf(lines) & body

proc serve(server: Socket) {.thread.} =
  {.cast(gcsafe).}:
    while true:
      var client: Socket
      try: server.accept(client)
      except CatchableError: break
      if serverStop:
        client.close()
        break
      try:
        var request = ""
        while not request.endsWith("\r\n\r\n"):
          let received = client.recv(1, timeout = 2000)
          if received.len == 0: break
          request.add received
        let target = request.splitLines()[0].splitWhitespace()[1]
        withLock seenLock: seenPaths.add target
        var path = target
        if path.startsWith("http://"):
          path = path[7 .. ^1]
          path = path[path.find('/') .. ^1]
        let route = routes.getOrDefault(path, Route(response: reply("HTTP/1.1 404 Not Found")))
        client.send(route.response)
      except CatchableError:
        discard
      client.close()

var
  server: Socket
  serverThread: Thread[Socket]
  baseUrl: string
  basePort: int

proc startServer() =
  initLock(seenLock)
  server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(0), "127.0.0.1")
  server.listen()
  basePort = server.getLocalAddr()[1].int
  baseUrl = "http://127.0.0.1:" & $basePort
  createThread(serverThread, serve, server)

proc stopServer() =
  serverStop = true
  try:
    let wake = newSocket()
    wake.connect("127.0.0.1", Port(basePort))
    wake.close()
  except CatchableError: discard
  joinThread(serverThread)
  server.close()

proc redirect(status: int, location: string): Route =
  Route(response: reply("HTTP/1.1 " & $status & " Redirect", ["Location: " & location]))

proc ok(body: string, headers: openArray[string] = []): Route =
  Route(response: reply("HTTP/1.1 200 OK", headers, body))

startServer()
routes = initTable[string, Route]()
routes["/feed"] = ok("<rss/>")
routes["/moved"] = redirect(301, "/feed")
routes["/found"] = redirect(302, "/feed")
routes["/moved-then-found"] = redirect(301, "/found")
routes["/found-then-moved"] = redirect(302, "/moved")
routes["/permanent"] = redirect(308, baseUrl & "/feed")
routes["/loop"] = redirect(302, "/loop")
routes["/no-location"] = Route(response: reply("HTTP/1.1 302 Found"))
routes["/not-modified"] = Route(response: reply("HTTP/1.1 304 Not Modified", ["ETag: \"v1\""]))
routes["/gzip"] = ok(zippy.compress("<rss>zipped</rss>", dataFormat = dfGzip), ["Content-Encoding: gzip"])
routes["/dup"] = ok("x", ["Link: <a>", "Link: <b>"])
routes["/big"] = ok("<html><head><meta property=\"og:image\" content=\"x.jpg\"></head>" & repeat("<p>text</p>", 30_000) & "</html>")
routes["/truncated"] = Route(
  response: crlf("HTTP/1.1 200 OK", "Connection: close", "Content-Length: 100") & "only ten b",
  closeEarly: true)

suite "winhttp.httpGet / httpRequest against a local server":
  var session: HINTERNET

  setup:
    session = openSession()

  teardown:
    closeSession(session)

  test "a plain 200 returns the body":
    let response = httpGet(session, baseUrl & "/feed", 5000)
    check response.statusCode == 200
    check response.body == "<rss/>"
    check response.permanentUrl == ""

  test "a 301 is followed and reported as the permanent URL":
    let response = httpGet(session, baseUrl & "/moved", 5000)
    check response.statusCode == 200
    check response.body == "<rss/>"
    check response.permanentUrl == baseUrl & "/feed"

  test "a 308 with an absolute Location is permanent too":
    check httpGet(session, baseUrl & "/permanent", 5000).permanentUrl == baseUrl & "/feed"

  test "a 302 is followed but not reported as permanent":
    let response = httpGet(session, baseUrl & "/found", 5000)
    check response.statusCode == 200
    check response.permanentUrl == ""

  test "only the leading run of permanent hops counts":
    # 301 -> 302 -> 200: permanent up to where the temporary hop starts
    check httpGet(session, baseUrl & "/moved-then-found", 5000).permanentUrl == baseUrl & "/found"
    # 302 -> 301 -> 200: the chain doesn't start permanent, so nothing is
    check httpGet(session, baseUrl & "/found-then-moved", 5000).permanentUrl == ""

  test "a redirect loop stops at the hop limit and returns the 3xx":
    check httpGet(session, baseUrl & "/loop", 5000).statusCode == 302

  test "a redirect without Location is returned as is":
    check httpGet(session, baseUrl & "/no-location", 5000).statusCode == 302

  test "a 304 comes back without a body":
    let response = httpGet(session, baseUrl & "/not-modified", 5000, etag = "\"v1\"")
    check response.statusCode == 304
    check response.body == ""
    check response.headers["etag"] == "\"v1\""

  test "a gzip body is decompressed":
    check httpGet(session, baseUrl & "/gzip", 5000).body == "<rss>zipped</rss>"

  test "repeated response headers are joined":
    check httpGet(session, baseUrl & "/dup", 5000).headers["link"] == "<a>, <b>"

  test "an unknown path is a normal 404, not an exception":
    check httpGet(session, baseUrl & "/missing", 5000).statusCode == 404

  test "a body shorter than its Content-Length raises WinHttpError":
    expect WinHttpError:
      discard httpGet(session, baseUrl & "/truncated", 5000)

  test "maxBodyBytes: only the start of a large body, no Content-Length check":
    let response = httpGet(session, baseUrl & "/big", 5000, maxBodyBytes = 20_000)
    check response.statusCode == 200
    check response.body.len >= 20_000 and response.body.len < 100_000
    check response.body.startsWith("<html><head><meta property=\"og:image\"")
    check httpGet(session, baseUrl & "/truncated", 5000, maxBodyBytes = 5).body == "only ten b"

  test "a refused connection raises WinHttpError":
    expect WinHttpError:
      discard httpGet(session, "http://127.0.0.1:1/", 2000)

  test "a named proxy receives the request in absolute form":
    let viaProxy = openSession(proxy = "127.0.0.1:" & $basePort)
    defer: closeSession(viaProxy)
    withLock seenLock: seenPaths.setLen(0)
    let response = httpGet(viaProxy, "http://feeds.invalid/feed", 5000)
    check response.statusCode == 200
    check response.body == "<rss/>"
    withLock seenLock:
      check seenPaths == @["http://feeds.invalid/feed"]

stopServer()
