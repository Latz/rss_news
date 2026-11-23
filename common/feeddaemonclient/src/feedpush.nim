## Push from a Linux feeddaemon (feeddaemon/API.md, "Push"): one open connection that announces new articles,
## so the owner sleeps until something happens instead of asking every minute.
##   local   the Unix socket's `watch` action: one JSON line per event, an empty line as heartbeat
##   remote  HTTP(S) `GET /events` with the bearer token (Server-Sent Events, ": ping" as heartbeat)
## Linux, no thread of its own: `fd` is waited on by the owner's loop (feedlink, the app workers) next to its own
## handles; when it turns readable the owner calls `drain`, which tells events from heartbeats.
## Linux: std/net (https needs -d:ssl). Windows: only the remote case (the local pipe daemon signals a kernel event
## instead); a thread keeps `GET /events` open through WinHTTP and signals `newsEvent` when articles are announced.
import std/[strutils, uri]
import feedproto

const
  ConnectTimeoutMs = 3000
  FirstBackoffMs = 5_000'i64
  MaxBackoffMs = 300_000'i64

proc scanEvents*(pending: var string, chunk: string, latestId: var int64): bool =
  ## Takes received SSE bytes; true if a complete line announced new articles. A partial last line waits in
  ## `pending`; `id:` lines move `latestId` (where a reconnect resumes).
  pending.add(chunk)
  var start = 0
  while true:
    let lineEnd = pending.find('\n', start)
    if lineEnd < 0: break
    let line = pending[start ..< lineEnd].strip()
    if line.startsWith("id:"):
      try: latestId = max(latestId, parseBiggestInt(line[3 .. ^1].strip()))
      except ValueError: discard
    elif "new_articles" in line: result = true
    start = lineEnd + 1
  pending = pending[start .. ^1]
  if pending.len > 65536: pending.setLen(0)    # the daemon never sends a line that long

when not defined(windows):
  import std/[net, nativesockets, json, monotimes]
  from std/posix import TPollfd, poll, POLLIN

  type
    PushKind* = enum pkLocal, pkRemote
    PushLink* = object
      socket: Socket
      connected: bool
      nextTryMs: int64        ## monotonic ms of the next connect attempt
      backoffMs: int64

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

else:
  import std/[locks, atomics, os]
  import winim/lean
  import winim/inc/winhttp as wh
  import winhttp_backend

  const
    ReceiveTimeoutMs = 90_000   # the daemon sends a heartbeat every 30 s: silence this long = the connection is dead
    IgnoreCertErrors = DWORD(wh.SECURITY_FLAG_IGNORE_UNKNOWN_CA or wh.SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE or
                             wh.SECURITY_FLAG_IGNORE_CERT_CN_INVALID or wh.SECURITY_FLAG_IGNORE_CERT_DATE_INVALID)

  type
    PushArgs = tuple[shared: ptr PushShared, url, token: string, insecure: bool, afterId: int64]
    PushShared = object
      lock: Lock
      request: HINTERNET            ## the open /events request; whoever stops it first closes it (under `lock`)
      stop, connected, done: Atomic[bool]
      event: HANDLE                 ## auto-reset, signalled when the daemon announced new articles
      stopEvent: HANDLE             ## manual-reset, ends the backoff wait
      thread: Thread[PushArgs]
    PushLink* = object
      shared: ptr PushShared

  proc statusCode(request: HINTERNET): int =
    var code: DWORD = 0
    var size = DWORD(sizeof(code))
    if WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, LPCWSTR(nil),
                           addr code, addr size, nil) != 0: result = int(code)

  proc streamOnce(s: ptr PushShared, session: HINTERNET, args: PushArgs, afterId: var int64): bool =
    ## One `GET /events` until it ends; true if the daemon accepted it (200).
    let target = parseUri(normalizeDaemonUrl(args.url))
    let tls = target.scheme == "https"
    let port = if target.port.len > 0: parseInt(target.port) elif tls: 443 else: 80
    let connection = WinHttpConnect(session, newWideCString(target.hostname), WORD(port), DWORD(0))
    if connection == nil: return
    defer: discard WinHttpCloseHandle(connection)
    let path = target.path & "/events?after_id=" & $afterId
    let request = WinHttpOpenRequest(connection, newWideCString("GET"), newWideCString(path), LPCWSTR(nil),
                                     LPCWSTR(nil), nil, if tls: DWORD(WINHTTP_FLAG_SECURE) else: DWORD(0))
    if request == nil: return
    withLock s.lock:
      if s.stop.load:
        discard WinHttpCloseHandle(request)
        return
      s.request = request
    defer:
      withLock s.lock:
        if s.request != nil:
          discard WinHttpCloseHandle(s.request)
          s.request = nil
    discard WinHttpSetTimeouts(request, ConnectTimeoutMs, ConnectTimeoutMs, ConnectTimeoutMs, ReceiveTimeoutMs)
    if args.insecure and tls:
      var flags = IgnoreCertErrors
      discard WinHttpSetOption(request, WINHTTP_OPTION_SECURITY_FLAGS, addr flags, DWORD(sizeof(flags)))
    # raises on CR/LF in the token (header injection); identity: the stream is read as it arrives
    let headers = newWideCString(buildHeaderBlock(@["Authorization: Bearer " & args.token,
                                                    "Accept: text/event-stream"], compressed = false))
    var sent = WinHttpSendRequest(request, headers, DWORD(-1), nil, 0, 0, DWORD_PTR(0)) != 0
    if not sent and GetLastError() == ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:   # a daemon that asks for a client cert
      discard WinHttpSetOption(request, WINHTTP_OPTION_CLIENT_CERT_CONTEXT, nil, DWORD(0))
      sent = WinHttpSendRequest(request, headers, DWORD(-1), nil, 0, 0, DWORD_PTR(0)) != 0
    if not sent or WinHttpReceiveResponse(request, nil) == 0: return
    if request.statusCode != 200: return    # 401, 404 of an older daemon, ...: try again later
    result = true
    s.connected.store(true)
    var pending = ""
    while not s.stop.load:
      var available: DWORD = 0
      if WinHttpQueryDataAvailable(request, addr available) == 0 or available == 0: break   # closed, timed out, cancelled
      var chunk = newString(int(available))
      var got: DWORD = 0
      if WinHttpReadData(request, addr chunk[0], available, addr got) == 0 or got == 0: break
      chunk.setLen(int(got))
      if scanEvents(pending, chunk, afterId): discard SetEvent(s.event)

  proc pushMain(args: PushArgs) {.thread.} =
    {.cast(gcsafe).}:
      let s = args.shared
      var afterId = args.afterId
      var backoff = 0'i64
      var session: HINTERNET = nil
      try: session = openSession()
      except CatchableError: discard
      while session != nil and not s.stop.load:
        var accepted = false
        try: accepted = streamOnce(s, session, args, afterId)
        except CatchableError: discard
        s.connected.store(false)
        backoff = if accepted or backoff == 0: FirstBackoffMs else: min(backoff * 2, MaxBackoffMs)
        discard WaitForSingleObject(s.stopEvent, DWORD(backoff))
      if session != nil: closeSession(session)
      s.done.store(true)

  proc isConnected*(link: PushLink): bool = link.shared != nil and link.shared.connected.load
  proc newsEvent*(link: PushLink): HANDLE =
    ## Signalled (auto-reset) when the daemon announced new articles; 0 = no push thread.
    if link.shared != nil: link.shared.event else: 0
  proc due*(link: PushLink): bool = link.shared == nil or link.shared.done.load
    ## The thread reconnects by itself; it is only started again if it could not even open a WinHTTP session.

  proc close*(link: var PushLink) =
    let s = link.shared
    if s == nil: return
    link.shared = nil
    s.stop.store(true)
    discard SetEvent(s.stopEvent)
    withLock s.lock:                  # cancels the blocking read on the open request
      if s.request != nil:
        discard WinHttpCloseHandle(s.request)
        s.request = nil
    for _ in 0 ..< 50:
      if s.done.load: break
      sleep(40)
    # shortcut: a thread still stuck in WinHTTP after 2 s keeps its memory and handles (leaked, never freed
    # under it); it ends by itself at the latest at the receive timeout.
    if not s.done.load: return
    joinThread(s.thread)
    discard CloseHandle(s.event)
    discard CloseHandle(s.stopEvent)
    deinitLock(s.lock)
    deallocShared(s)

  proc connectRemote*(link: var PushLink, url, token: string, insecure: bool, afterId: int64) =
    ## Starts the thread that keeps `GET /events` open (and reconnects with backoff).
    link.close()
    let s = createShared(PushShared)
    initLock(s.lock)
    s.event = CreateEventW(nil, FALSE, FALSE, nil)
    s.stopEvent = CreateEventW(nil, TRUE, FALSE, nil)
    createThread(s.thread, pushMain, (shared: s, url: url, token: token, insecure: insecure, afterId: afterId))
    link.shared = s
