## An external feeddaemon over HTTP: POST <url>/rpc with a bearer token (see feeddaemon/API.md).
## `remoteCall` fits feedbackend.RemoteCall / feedpair.PairCall and answers like daemonCall: a transport failure is
## {"ok":false,"error":NotReachable}. Needs feedcore/http and its platform backend (winhttp / stdhttp) on the path.
## Everything here blocks for up to the timeout: background threads only.
import std/[json, strutils]
import feedcore/http
import ./[daemonclient, feedproto]
export normalizeDaemonUrl

const
  RpcTimeoutMs* = 6000
  ClientAgent = "feeddaemonclient/1.0"

proc post(url, token: string, insecure: bool, req: JsonNode, timeoutMs: int): tuple[reply: JsonNode, transportError: string] =
  var session: HttpSession
  try:
    session = openSession(ClientAgent)
    let response = httpPostJson(session, normalizeDaemonUrl(url) & "/rpc", timeoutMs, $req, token, insecure)
    if response.statusCode == 401:
      return (%*{"ok": false, "error": "invalid or missing token", "code": "unauthorized"}, "")
    try:
      result.reply = parseJson(response.body)
      if result.reply.kind != JObject: result.reply = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result.reply = %*{"ok": false, "error": "HTTP " & $response.statusCode}
  except CatchableError as e:
    result = (unreachable(), if e.msg.len > 0: e.msg else: "failed")
  finally:
    if session != nil: closeSession(session)

proc remoteCallTimeout*(url, token: string, insecure: bool, req: JsonNode, timeoutMs: int): JsonNode {.gcsafe.} =
  {.cast(gcsafe).}:
    result = post(url, token, insecure, req, timeoutMs).reply

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  remoteCallTimeout(url, token, insecure, req, RpcTimeoutMs)

proc transportReason*(message: string): string =
  ## A transport exception as text for the user. WinHTTP: 12175 = TLS certificate refused, 12029 = connection refused.
  let lower = message.toLowerAscii
  if "12175" in lower or "certificate" in lower: "certificate not trusted (allow untrusted certificates in the settings)"
  elif "12029" in lower or "refused" in lower: "not reachable (connection refused)"
  else: "not reachable (" & message & ")"

proc checkRemote*(url, token: string, insecure: bool): string =
  ## "Test connection": a ping with the token. "" = fine, else the reason for the user.
  var answer: tuple[reply: JsonNode, transportError: string]
  {.cast(gcsafe).}:
    answer = post(url, token, insecure, %*{"action": "ping"}, RpcTimeoutMs)
  if answer.reply.isOk: ""
  elif answer.transportError.len > 0: transportReason(answer.transportError)
  else: answer.reply.errorText
