## Der externe feeddaemon (z. B. Linux) ueber HTTP: POST <url>/rpc mit Bearer-Token, beantwortet wie der
## Pipe-Client (ein Transportfehler heisst "daemon not reachable"). Blockiert bis zum Timeout und darf
## deshalb nur im feedlink-Thread laufen. Gleiche Form wie in newsboard und SignalGrid.
import std/[json, strutils]
import daemonclient
import feedcore/http

const RpcTimeoutMs = 6000

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  var session: HttpSession
  try:
    session = openSession("MyzelReader/0.1")
    let response = httpPostJson(session, url.strip(chars = {'/'}, leading = false) & "/rpc",
      RpcTimeoutMs, $req, token, insecure)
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
