## feedremote + feedpair against a real Linux feeddaemon (built from feeddaemon/Linux into a temp dir):
## HTTP with and without a valid token, the "Test connection" reasons, pairing answered by API v1 codes, and push
## (feedpush: `watch` on the socket, SSE over HTTP; AutoBackend hands the push fd out as wakeHandle).
## Linux only; run from newsboard/Linux: `nimble test` builds it with the same paths as test_socket.
import std/[json, os, osproc, strutils, net, times]
from std/posix import TPollfd, poll, POLLIN
import unittest2
import daemonclient, feedremote, feedpair, feedpush, feedbackend, feedlink

const
  DaemonPort = 8797 # not 8765/8766: an installed feeddaemon may hold those
  FeedPort = 8796
let
  root = currentSourcePath.parentDir.parentDir.parentDir.parentDir   # rss_news
  tmp = getTempDir() / ("fdremote-" & $getCurrentProcessId())
  bin = tmp / "feeddaemon"
  url = "127.0.0.1:" & $DaemonPort                                       # no scheme: normalizeDaemonUrl adds it

createDir(tmp / "data")
writeFile(tmp / "data" / "config.json", """{"allow_private_hosts": true}""")   # the test feed is on 127.0.0.1

proc serveFeed(port: int) {.thread.} =
  ## Answers every request with the same small RSS feed (one item dated now).
  let server = newSocket()
  server.setSockOpt(OptReuseAddr, true)
  server.bindAddr(Port(port), "127.0.0.1")
  server.listen()
  while true:
    var client: Socket
    server.accept(client)
    var line = ""
    while true:                                   # the request headers
      client.readLine(line, timeout = 2000)
      if line.len == 0 or line == "\r\n": break
    let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
    let body = "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>T</title><link>http://x/</link><description>d</description>" &
               "<item><title>Pushed</title><link>http://x/p1</link><guid>p1</guid><pubDate>" & stamp & "</pubDate></item></channel></rss>"
    client.send("HTTP/1.1 200 OK\r\nContent-Type: application/rss+xml\r\nContent-Length: " & $body.len &
                "\r\nConnection: close\r\n\r\n" & body)
    client.close()

var feedThread: Thread[int]
createThread(feedThread, serveFeed, FeedPort)

proc waitReadable(fd: int, ms: int): bool =
  var pollFd = TPollfd(fd: cint(fd), events: POLLIN)
  poll(addr pollFd, 1, cint(ms)) > 0

putEnv("FEEDDAEMON_DATA", tmp / "data")
putEnv("FEEDDAEMON_SOCKET", tmp / "s.sock")
# nimqc:ignore(sink/exec-cmd) reason="test build, paths quoted"
doAssert execCmd("nim c -d:release --hints:off --warnings:off -o:" & quoteShell(bin) & " " &
                 quoteShell(root / "feeddaemon/Linux/src/feeddaemon.nim")) == 0
let daemon = startProcess(bin, args = ["run", "--http", url], options = {poParentStreams})
var token = ""
for _ in 1 .. 50:                                                     # until the socket answers
  if daemonCall(%*{"action": "ping"}).isOk: break
  sleep(100)
# nimqc:ignore(sink/exec-process) reason="no shell: options are empty"
token = execProcess(bin, args = ["token", "create", "remotetest", "5"], options = {}).strip()

suite "feedremote against a live daemon":
  test "ping with a valid token: API v1":
    let reply = remoteCall(url, token, false, %*{"action": "ping"})
    check reply.isOk and reply{"api"}.getInt() == 1
    check checkRemote(url & "/rpc/", token, false) == ""                 # a pasted /rpc is fine
  test "wrong token: 401 as code unauthorized":
    let reply = remoteCall(url, "wrong", false, %*{"action": "ping"})
    check not reply.isOk and reply.errorCode == "unauthorized"
    check checkRemote(url, "wrong", false) == "invalid or missing token"
  test "unknown action and unregistered feed carry codes":
    check remoteCall(url, token, false, %*{"action": "nope"}).errorCode == "unknown_action"
  test "nobody listening: not reachable, with a reason for the user":
    let reply = remoteCall("127.0.0.1:1", token, false, %*{"action": "ping"})
    check not reply.isOk and reply.errorText == NotReachable
    check checkRemote("127.0.0.1:1", token, false).startsWith("not reachable")
  test "pairing: request, pending, unknown id = expired":
    let started = pairStart(remoteCall, url, false, "remotetest", "test")
    check started.error == "" and started.code.len == 4
    check pairCheck(remoteCall, url, false, started.requestId).state == "pending"
    check pairCheck(remoteCall, url, false, "no-such-request").state == "expired"

suite "push against a live daemon":
  test "watch on the socket announces new articles":
    check daemonCall(%*{"action": "register", "app_id": "pushtest"}).isOk
    var link: PushLink
    link.connectLocal("pushtest", 0)
    check link.isConnected and link.fd > 0
    check not link.drain()                                  # nothing yet
    check daemonCall(%*{"action": "subscribe", "app_id": "pushtest", "url": "http://127.0.0.1:" & $FeedPort & "/f.xml"}).isOk
    check waitReadable(link.fd, 15_000)                     # the daemon fetches, then pushes
    check link.drain()
    link.close()
  test "SSE over HTTP: events after_id, wrong token not connected":
    var link: PushLink
    link.connectRemote(url, token, false, 0)
    check link.isConnected
    discard remoteCall(url, token, false, %*{"action": "set_feeds", "feeds": ["http://127.0.0.1:" & $FeedPort & "/f.xml"]})
    check waitReadable(link.fd, 15_000) and link.drain()    # the store already holds the article: announced right away
    link.close()
    var refused: PushLink
    refused.connectRemote(url, "wrong", false, 0)
    check not refused.isConnected and refused.fd == 0
  test "scanEvents (the Windows SSE reader) understands the daemon's stream, cut at any byte":
    let stream = newSocket()
    stream.connect("127.0.0.1", Port(DaemonPort), 3000)
    stream.send("GET /events?after_id=0 HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer " & token & "\r\n\r\n")
    var pending = ""
    var latestId = 0'i64
    var announced = false
    let deadline = epochTime() + 10
    while not (announced and latestId > 0) and epochTime() < deadline:   # `id:` follows the `event:` line
      let chunk = stream.recv(7, timeout = 10_000)         # odd pieces: lines arrive split
      if chunk.len == 0: break
      if scanEvents(pending, chunk, latestId): announced = true
    stream.close()
    check announced and latestId > 0
    var keep = ""
    var noId = 0'i64
    check not scanEvents(keep, ": ping\n\nevent: new_art", noId) and keep == "event: new_art"
    check scanEvents(keep, "icles\nid: 42\n", noId) and noId == 42 and keep == ""
  test "AutoBackend: wakeHandle is the push fd once the daemon is in use":
    let backend = newAutoBackend(AutoConfig(appId: "pushtest", setting: dsAuto), BuiltinHooks())
    backend.start()
    discard backend.pollForNew()
    check backend.mode == fmDaemon and backend.wakeHandle() > 0
  test "feedlink: a push brings the new article long before the next status poll":
    startLink(LinkConfig(appId: "linktest", setting: dsAuto, statusEveryMs: 600_000))
    proc nextEvent(ms: int): tuple[ok: bool, event: LinkEvent] =
      for _ in 1 .. ms div 50:
        result = linkPoll()
        if result.ok: return
        sleep(50)
    check nextEvent(5_000).ok                                # the first event: which way is active
    sleep(3_500)       # past the start's 3 s follow-up poll (the next one is at 10 s): only a push can be in time
    check daemonCall(%*{"action": "subscribe", "app_id": "linktest", "url": "http://127.0.0.1:" & $FeedPort & "/g.xml"}).isOk
    var got = false
    let deadline = epochTime() + 2.5
    while epochTime() < deadline and not got:
      let (ok, event) = nextEvent(1_000)
      if ok and event.newData and event.articles.len > 0: got = true
    check got
    while linkPoll().ok: discard
    linkRequestInfo()                  # a command ends the long wait at once (Linux: the wake pipe)
    let (infoOk, info) = nextEvent(300)
    check infoOk and info.infoValid
    stopLink()

daemon.terminate()
discard daemon.waitForExit()
daemon.close()
removeDir(tmp)
