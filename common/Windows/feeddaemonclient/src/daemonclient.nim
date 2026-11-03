## Pipe client for the feeddaemon: one JSON request out, one JSON reply back (see feeddaemon/Windows/usage.md).
## Blocks for up to 2 s, so call it from a background thread only.
import std/json
import winim/lean
import feedproto
export feedproto.pipeName, feedproto.NotReachable

proc unreachable*(): JsonNode = %*{"ok": false, "error": NotReachable}

proc isOk*(reply: JsonNode): bool = reply.kind == JObject and reply{"ok"}.getBool()

proc errorText*(reply: JsonNode): string =
  if reply.kind == JObject: reply{"error"}.getStr("unknown error") else: "unknown error"

proc daemonCall*(req: JsonNode): JsonNode =
  let requestText = $req
  var reply = newString(2 * 1024 * 1024)   # list_feeds for thousands of feeds; a reply that does not fit fails the call
  var bytesRead: DWORD
  # CallNamedPipeW = connect, send, wait for the reply, disconnect in one call;
  # waits up to 2 s when every pipe instance is busy
  if CallNamedPipeW(pipeName(), unsafeAddr requestText[0], DWORD(requestText.len),
                    addr reply[0], DWORD(reply.len), addr bytesRead, 2000) == 0:
    return unreachable()
  reply.setLen(bytesRead)
  try:
    result = parseJson(reply)
    if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
  except CatchableError:
    result = %*{"ok": false, "error": "malformed reply"}
