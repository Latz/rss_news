## An external feeddaemon over HTTP (POST <url>/rpc with a bearer token), the transport feedlink uses in dsRemote.
import std/json
import feedcore/http
import daemonclient

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  ## Answered like the socket client; a transport failure is "daemon not reachable". Blocks: feedlink thread only.
  var session: HttpSession
  try:
    session = openSession("GlanceNews/1.0")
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
