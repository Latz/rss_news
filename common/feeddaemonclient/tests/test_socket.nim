## The Unix-socket client against a tiny fake daemon (one JSON line in, one JSON line out).
import std/[json, net, nativesockets, os]
import unittest2
import daemonclient, feedproto, feedsdb

var serverThread: Thread[string]

proc serve(path: string) {.thread.} =
  let server = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
  server.bindUnix(path)
  server.listen()
  for _ in 1 .. 3:
    var client: Socket
    server.accept(client)
    var line = ""
    client.readLine(line)
    let request = parseJson(line)
    case request{"action"}.getStr()
    of "ping": client.send("{\"ok\":true}\n")
    of "bad": client.send("not json\n")
    else: client.send($(%*{"ok": false, "error": "unknown action"}) & "\n")
    client.close()
  server.close()

suite "daemon socket client":
  test "ping, malformed and error replies against a fake daemon, then: no daemon at all":
    let path = getTempDir() / ("fdtest-" & $getCurrentProcessId() & ".sock")
    putEnv("FEEDDAEMON_SOCKET", path)
    removeFile(path)
    check socketPath() == path
    createThread(serverThread, serve, path)
    sleep(300)   # fileExists is false for a socket: give the fake daemon a moment to listen
    check daemonCall(%*{"action": "ping"}).isOk
    let bad = daemonCall(%*{"action": "bad"})
    check not bad.isOk and bad.errorText == "malformed reply"
    let other = daemonCall(%*{"action": "nope"})
    check not other.isOk and other.errorText == "unknown action"
    joinThread(serverThread)
    removeFile(path)
    let gone = daemonCall(%*{"action": "ping"})   # nobody listens any more
    check not gone.isOk and gone.errorText == NotReachable
  test "the pull model has no feeds.db rows":
    check readArticles("/nonexistent/feeds.db", 0).len == 0
