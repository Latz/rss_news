## The external feeddaemon over HTTP (POST <url>/rpc with a bearer token) and the checks of the settings window's
## FeedDaemon tab. Ported from newsboard's daemonfeed.nim. Everything here blocks: call it from background threads only
## (the worker, or the helper thread of "Test connection").
import std/[json, strutils]
import feedcore/http
import daemonclient
import ./[config, uitypes]
import platform

const UserAgent = "EchoChamber/0.1"

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  ## Answered like the pipe client (a transport failure is "daemon not reachable").
  var session: HttpSession
  try:
    session = openSession(UserAgent)
    let response = httpPostJson(session, url & "/rpc", 6000, $req, token, insecure)
    if response.statusCode == 401: return %*{"ok": false, "error": "invalid or missing token"}
    try:
      result = parseJson(response.body)
      if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result = %*{"ok": false, "error": "HTTP " & $response.statusCode}
  except CatchableError:
    result = unreachable()
  finally:
    if session != nil: closeSession(session)

proc checkRemote*(url, token: string, insecure: bool): string =
  ## "" = the external daemon answers a ping with this token, otherwise the reason.
  let reply = remoteCall(url, token, insecure, %*{"action": "ping"})
  if reply.isOk: return ""
  if reply.errorText != NotReachable: return reply.errorText
  var session: HttpSession
  try:
    session = openSession(UserAgent)
    discard httpPostJson(session, url & "/rpc", 6000, "{}", token, insecure)
    result = "not reachable"
  except CatchableError as e:
    # WinHTTP: 12175 = the TLS certificate was refused (untrusted / wrong name), 12029 = connection refused
    let message = e.msg.toLowerAscii
    result = if "12175" in message or "certificate" in message: "certificate not trusted (see \"Ignore certificate errors\")"
             elif "12029" in message or "refused" in message: "not reachable (connection refused)"
             else: "not reachable (" & e.msg & ")"
  finally:
    if session != nil: closeSession(session)

proc localDaemonFound*(): bool = daemonCall(%*{"action": "ping"}).isOk

# ---- "Test connection" on a helper thread --------------------------------------------------------------------
type DaemonTestArgs = object
  url, token: string
  insecure: bool

var
  testChan: Channel[string]
  testThread: Thread[DaemonTestArgs]

testChan.open()

proc runDaemonTest(args: DaemonTestArgs) {.thread.} =
  {.cast(gcsafe).}:
    testChan.send checkRemote(args.url, args.token, args.insecure)
    postUi(ueDaemonTest)

proc startDaemonTest*(url, token: string, insecure: bool) =
  ## One test at a time: wait for ueDaemonTest and call `finishDaemonTest` before the next.
  createThread(testThread, runDaemonTest, DaemonTestArgs(url: normalizeDaemonUrl(url), token: token, insecure: insecure))

proc finishDaemonTest*(): string =
  ## "" = connection ok, else the reason.
  result = testChan.recv()
  joinThread(testThread)
