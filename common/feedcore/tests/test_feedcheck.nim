## checkReport / formatReport against a tiny local HTTP server: a feed with dated items, a 404, a non-feed page, a closed port.
import std/[net, json, strutils, os]
import unittest2
import feedcore/feedcheck

const Rss = """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x/</link><description>d</description>
<item><title>Old</title><link>http://x/1</link><pubDate>Mon, 02 Jan 2006 15:04:05 GMT</pubDate></item>
<item><title>New</title><link>http://x/2</link><pubDate>Tue, 03 Jan 2006 15:04:05 GMT</pubDate></item></channel></rss>"""

let port = 49000 + getCurrentProcessId() mod 1000

proc serve(port: int) {.thread.} =
  let server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(port), "127.0.0.1")
  server.listen()
  while true:
    var client: Socket
    server.accept(client)
    try:
      let path = client.recvLine(timeout = 5000).split(' ')[1]
      while client.recvLine(timeout = 5000).len > 2: discard
      let (status, body) = case path
        of "/feed": ("200 OK", Rss)
        of "/page": ("200 OK", "<html>no feed</html>")
        else: ("404 Not Found", "nope")
      client.send("HTTP/1.1 " & status & "\r\nContent-Type: text/xml\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)
    except CatchableError: discard
    client.close()

var serverThread: Thread[int]
createThread(serverThread, serve, port)
sleep 300

proc check(path: string, onPort = port): JsonNode = checkReport("http://127.0.0.1:" & $onPort & path, 5000, "test/1")

suite "feedcheck":
  test "a valid feed: items, newest and oldest":
    let report = check("/feed")
    check report["feed_ok"].getBool()
    check report["items"].getInt() == 2
    check report["newest"]["title"].getStr() == "New"
    check report["oldest"]["title"].getStr() == "Old"
    check "Result:       OK, valid feed with 2 items" in formatReport(report, "by test")
  test "HTTP 404 is reachable but not OK":
    let report = check("/missing")
    check report["status"].getInt() == 404
    check "reachable, but HTTP 404" in formatReport(report, "by test")
  test "a page that is no feed":
    let report = check("/page")
    check report["reached"].getBool() and not report["feed_ok"].getBool()
    check "not a valid feed" in formatReport(report, "by test")
  test "a closed port is not reachable":
    let report = check("/feed", port + 1500)
    check not report["reached"].getBool()
    check "NOT reachable" in formatReport(report, "by test")
