## Unix-socket client for the feeddaemon: one JSON line out, one JSON line back (see feeddaemon/Linux/README.md).
## Blocks for up to 2 s, so call it from a background thread only.
import std/[json, net, nativesockets]
import feedproto
export feedproto.socketPath, feedproto.NotReachable

const CallTimeoutMs = 2000

proc unreachable*(): JsonNode = %*{"ok": false, "error": NotReachable}

proc isOk*(reply: JsonNode): bool = reply.kind == JObject and reply{"ok"}.getBool()

proc errorText*(reply: JsonNode): string =
  if reply.kind == JObject: reply{"error"}.getStr("unknown error") else: "unknown error"

proc daemonCall*(req: JsonNode): JsonNode =
  var socket: Socket
  try:
    socket = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
    socket.connectUnix(socketPath())
    socket.send($req & "\n")
    var line = ""
    socket.readLine(line, timeout = CallTimeoutMs)
    if line.len == 0: return unreachable()
    result = parseJson(line)
    if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
  except JsonParsingError:
    result = %*{"ok": false, "error": "malformed reply"}
  except CatchableError:
    result = unreachable()
  finally:
    if socket != nil: socket.close()
