## Pipe client for the feeddaemon: one JSON request out, one JSON reply back (see feeddaemon/Windows/usage.md).
## Blocks for up to 2 s, so call it from a background thread only.
import std/json
import winim/lean
import feedproto
export feedproto.pipeName, feedproto.NotReachable

proc unreachable*(): JsonNode = %*{"ok": false, "error": NotReachable}

proc isOk*(r: JsonNode): bool = r.kind == JObject and r{"ok"}.getBool()

proc errorText*(r: JsonNode): string =
  if r.kind == JObject: r{"error"}.getStr("unknown error") else: "unknown error"

proc daemonCall*(req: JsonNode): JsonNode =
  let msg = $req
  var reply = newString(256 * 1024)
  var got: DWORD
  # CallNamedPipeW = connect, send, wait for the reply, disconnect in one call;
  # waits up to 2 s when every pipe instance is busy
  if CallNamedPipeW(pipeName(), unsafeAddr msg[0], DWORD(msg.len),
                    addr reply[0], DWORD(reply.len), addr got, 2000) == 0:
    return unreachable()
  reply.setLen(got)
  try:
    result = parseJson(reply)
    if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
  except CatchableError:
    result = %*{"ok": false, "error": "malformed reply"}
