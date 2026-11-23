## Push from a Linux feeddaemon (feeddaemon/API.md, "Push"): one open connection that announces new articles,
## so the owner sleeps until something happens instead of asking every minute.
##   local   the Unix socket's `watch` action: one JSON line per event, an empty line as heartbeat
##   remote  HTTP(S) `GET /events` with the bearer token (Server-Sent Events, ": ping" as heartbeat)
## No thread of its own: `fd` is waited on by the owner's loop (feedlink, the app workers) next to its own
## handles; when it turns readable the owner calls `drain`, which tells events from heartbeats.
## Linux only (std/net; https needs -d:ssl). On Windows the local daemon signals a kernel event instead.
import std/[net, nativesockets, json, strutils, uri, monotimes]
from std/posix import TPollfd, poll, POLLIN
import feedproto

type
  PushKind* = enum pkLocal, pkRemote
  PushLink* = object
    socket: Socket
    connected: bool
    nextTryMs: int64        ## monotonic ms of the next connect attempt
    backoffMs: int64

const
  ConnectTimeoutMs = 3000
  FirstBackoffMs = 5_000'i64
  MaxBackoffMs = 300_000'i64

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000

proc isConnected*(link: PushLink): bool = link.connected

proc fd*(link: PushLink): int =
  ## The descriptor to wait on (readable = event, heartbeat or end of stream); 0 = not connected.
  if link.connected: int(link.socket.getFd()) else: 0

proc close*(link: var PushLink) =
  if link.socket != nil:
    try: link.socket.close() except CatchableError: discard
  link.socket = nil
  link.connected = false

proc failed(link: var PushLink) =
  link.close()
  link.backoffMs = if link.backoffMs == 0: FirstBackoffMs else: min(link.backoffMs * 2, MaxBackoffMs)
  link.nextTryMs = nowMs() + link.backoffMs

proc due*(link: PushLink): bool = not link.connected and nowMs() >= link.nextTryMs

proc connectLocal*(link: var PushLink, appId: string, afterId: int64) =
  ## `watch` on the local socket; the daemon answers {"ok":true} and then keeps the connection open.
  link.close()
  try:
    link.socket = newSocket(AF_UNIX, SOCK_STREAM, IPPROTO_IP)
    link.socket.connectUnix(socketPath())
    link.socket.send($(%*{"action": "watch", "app_id": appId, "after_id": afterId}) & "\n")
    var line = ""
    link.socket.readLine(line, timeout = ConnectTimeoutMs)
    if not parseJson(line){"ok"}.getBool(): (link.failed(); return)
    link.connected = true
    link.backoffMs = 0
  except CatchableError:
    link.failed()

proc connectRemote*(link: var PushLink, url, token: string, insecure: bool, afterId: int64) =
  ## `GET /events` on an external daemon; only a 200 counts (401, 404 of an older daemon, ...: try again later).
  link.close()
  try:
    let target = parseUri(normalizeDaemonUrl(url))
    let tls = target.scheme == "https"
    let port = if target.port.len > 0: Port(parseInt(target.port)) elif tls: Port(443) else: Port(80)
    link.socket = newSocket()
    when defined(ssl):
      if tls:
        let context = newContext(verifyMode = if insecure: CVerifyNone else: CVerifyPeer)
        context.wrapSocket(link.socket)
    else:
      if tls: (link.failed(); return)     # built without -d:ssl: no https push, the timed poll stays
    link.socket.connect(target.hostname, port, ConnectTimeoutMs)
    let path = (if target.path.len > 0: target.path else: "") & "/events?after_id=" & $afterId
    link.socket.send("GET " & path & " HTTP/1.1\r\nHost: " & target.hostname & "\r\nAuthorization: Bearer " & token &
                     "\r\nAccept: text/event-stream\r\n\r\n")
    var line = ""
    link.socket.readLine(line, timeout = ConnectTimeoutMs)
    if not line.startsWith("HTTP/1.1 200"): (link.failed(); return)
    while true:                         # the headers, up to the blank line (readLine: "\r\n"; "" = closed)
      link.socket.readLine(line, timeout = ConnectTimeoutMs)
      if line.len == 0: (link.failed(); return)
      if line == "\r\n": break
    link.connected = true
    link.backoffMs = 0
  except CatchableError:
    link.failed()

proc readable(fd: SocketHandle): bool =
  var pollFd = TPollfd(fd: fd.cint, events: POLLIN)
  poll(addr pollFd, 1, 0) > 0

proc drain*(link: var PushLink): bool =
  ## Reads what has arrived without blocking; true if it announced new articles. A closed stream is
  ## closed here too and connected again (with backoff) by the owner's next `due` check.
  if not link.connected: return false
  try:
    while link.socket.hasDataBuffered or readable(link.socket.getFd()):
      var line = ""
      link.socket.readLine(line, timeout = 1000)
      if line.len == 0: (link.failed(); return)   # std/net: "" = closed, a heartbeat's empty line reads as "\r\n"
      if "new_articles" in line: result = true
  except CatchableError:
    link.failed()
