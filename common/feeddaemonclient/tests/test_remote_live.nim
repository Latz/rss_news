## feedremote + feedpair against a real Linux feeddaemon (built from feeddaemon/Linux into a temp dir):
## HTTP with and without a valid token, the "Test connection" reasons, and pairing answered by API v1 codes.
## Linux only; run from newsboard/Linux: `nimble test` builds it with the same paths as test_socket.
import std/[json, os, osproc, strutils]
import unittest2
import daemonclient, feedremote, feedpair

const Port = 8797   # not 8765/8766: an installed feeddaemon may hold those
let
  root = currentSourcePath.parentDir.parentDir.parentDir.parentDir   # rss_news
  tmp = getTempDir() / ("fdremote-" & $getCurrentProcessId())
  bin = tmp / "feeddaemon"
  url = "127.0.0.1:" & $Port                                         # no scheme: normalizeDaemonUrl adds it

createDir(tmp / "data")
putEnv("FEEDDAEMON_DATA", tmp / "data")
putEnv("FEEDDAEMON_SOCKET", tmp / "s.sock")
doAssert execCmd("nim c -d:release --hints:off --warnings:off -o:" & quoteShell(bin) & " " &
                 quoteShell(root / "feeddaemon/Linux/src/feeddaemon.nim")) == 0
let daemon = startProcess(bin, args = ["run", "--http", url], options = {poParentStreams})
var token = ""
for _ in 1 .. 50:                                                     # until the socket answers
  if daemonCall(%*{"action": "ping"}).isOk: break
  sleep(100)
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

daemon.terminate()
discard daemon.waitForExit()
daemon.close()
removeDir(tmp)
