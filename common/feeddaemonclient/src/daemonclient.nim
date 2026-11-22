## Local client for the feeddaemon: one JSON request out, one JSON reply back (see feeddaemon/API.md).
## Linux: the Unix socket; Windows: the named pipe. Blocks for up to 2 s, so call it from a background thread only.
import std/json
import feedproto
export feedproto.NotReachable
when defined(windows):
  import winim/lean
  export feedproto.pipeName
else:
  import std/[net, nativesockets]
  export feedproto.socketPath

const CallTimeoutMs = 2000

proc unreachable*(): JsonNode = %*{"ok": false, "error": NotReachable}

proc isOk*(reply: JsonNode): bool = reply.kind == JObject and reply{"ok"}.getBool()

proc errorText*(reply: JsonNode): string =
  if reply.kind == JObject: reply{"error"}.getStr("unknown error") else: "unknown error"

proc errorCode*(reply: JsonNode): string =
  ## The API v1 error code ("not_found", "unknown_action", ...); "" from an older daemon or on success.
  if reply.kind == JObject: reply{"code"}.getStr() else: ""

proc malformed(): JsonNode = %*{"ok": false, "error": "malformed reply"}

when defined(windows):
  proc daemonCall*(req: JsonNode): JsonNode =
    let requestText = $req
    var reply = newString(2 * 1024 * 1024)   # list_feeds for thousands of feeds; a reply that does not fit fails the call
    var bytesRead: DWORD
    # CallNamedPipeW = connect, send, wait for the reply, disconnect in one call;
    # waits up to 2 s when every pipe instance is busy
    if CallNamedPipeW(pipeName(), unsafeAddr requestText[0], DWORD(requestText.len),
                      addr reply[0], DWORD(reply.len), addr bytesRead, CallTimeoutMs) == 0:
      return unreachable()
    reply.setLen(bytesRead)
    try:
      result = parseJson(reply)
      if result.kind != JObject: result = malformed()
    except CatchableError:
      result = malformed()
else:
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
      if result.kind != JObject: result = malformed()
    except JsonParsingError:
      result = malformed()
    except CatchableError:
      result = unreachable()
    finally:
      if socket != nil: socket.close()
