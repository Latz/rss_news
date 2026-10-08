## The external feeddaemon over HTTP (POST <url>/rpc with a bearer token) and the checks of the settings window's
## FeedDaemon tab. Ported from newsboard's daemonfeed.nim. Everything here blocks: call it from background threads only
## (the worker, or the helper thread of "Test connection").
import std/[json, strutils]
import winim/lean
import winhttp_backend
import daemonclient
import ./config

const
  WM_DAEMONTEST_READY* = WM_APP + 5
  UserAgent = "EchoChamber/0.1"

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
  let r = remoteCall(url, token, insecure, %*{"action": "ping"})
  if r.isOk: return ""
  if r.errorText != NotReachable: return r.errorText
  var session: HttpSession
  try:
    session = openSession(UserAgent)
    discard httpPostJson(session, url & "/rpc", 6000, "{}", token, insecure)
    result = "not reachable"
  except CatchableError as e:
    # 12175 = the TLS certificate was refused (untrusted / wrong name)
    result = if "12175" in e.msg: "certificate not trusted (see \"Ignore certificate errors\")"
             elif "12029" in e.msg: "not reachable (connection refused)"
             else: "not reachable (" & e.msg & ")"
  finally:
    if session != nil: closeSession(session)

proc localDaemonFound*(): bool = daemonCall(%*{"action": "ping"}).isOk

# ---- "Test connection" on a helper thread --------------------------------------------------------------------
type DaemonTestArgs = object
  hwnd: int
  url, token: string
  insecure: bool

var
  testChan: Channel[string]
  testThread: Thread[DaemonTestArgs]

testChan.open()

proc runDaemonTest(a: DaemonTestArgs) {.thread.} =
  {.cast(gcsafe).}:
    testChan.send checkRemote(a.url, a.token, a.insecure)
    discard PostMessageW(HWND(a.hwnd), WM_DAEMONTEST_READY, 0, 0)

proc startDaemonTest*(hwnd: HWND, url, token: string, insecure: bool) =
  ## One test at a time: wait for WM_DAEMONTEST_READY and call `finishDaemonTest` before the next.
  createThread(testThread, runDaemonTest, DaemonTestArgs(hwnd: int(hwnd), url: normalizeDaemonUrl(url), token: token, insecure: insecure))

proc finishDaemonTest*(): string =
  ## "" = connection ok, else the reason.
  result = testChan.recv()
  joinThread(testThread)
