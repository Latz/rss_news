## stdhttp_backend against a local server that answers like Caddy: a 304 without Content-Length, connection kept open
## unless the request asks to close it. Run on Linux: nim c -r tests/test_stdhttp.nim
import std/[net, strutils, monotimes, times]
import unittest2
import stdhttp_backend

const port = 18731

proc serve(dummy: int) {.thread.} =
  let server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(port), "127.0.0.1")
  server.listen()
  while true:
    var client: Socket
    server.accept(client)
    var request = ""
    while not request.endsWith("\r\n\r\n"):
      let part = client.recv(1, 2000)
      if part.len == 0: break
      request.add part
    if "if-none-match" in request.toLowerAscii():
      client.send("HTTP/1.1 304 Not Modified\r\nEtag: \"e1\"\r\nServer: Caddy\r\n\r\n")
    else:
      client.send("HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nContent-Length: 5\r\nEtag: \"e1\"\r\n\r\n<rss>")
    if "connection: close" in request.toLowerAscii(): client.close()   # else held open, as a keep-alive server does

var server: Thread[int]
createThread(server, serve, 0)

suite "stdhttp_backend":
  let session = openSession("test/1.0")
  let url = "http://127.0.0.1:" & $port & "/feed.xml"

  test "a 200 comes back with its body":
    let response = httpGet(session, url, 3000)
    check response.statusCode == 200 and response.body == "<rss>"

  test "a conditional GET answered 304 without Content-Length returns at once, not after the timeout":
    let started = getMonoTime()
    let response = httpGet(session, url, 3000, etag = "\"e1\"")
    check response.statusCode == 304 and response.body == ""
    check (getMonoTime() - started).inMilliseconds < 1500
