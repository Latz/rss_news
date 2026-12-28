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
import feedpush_common
export feedpush_common

when not defined(windows):
  import feedpush_posix
  export feedpush_posix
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

  proc sendStreamRequest(request: HINTERNET, token: string): bool =
    ## Sends the request and waits for the response headers.
    # raises on CR/LF in the token (header injection); identity: the stream is read as it arrives
    let headers = newWideCString(buildHeaderBlock(@["Authorization: Bearer " & token,
                                                    "Accept: text/event-stream"], compressed = false))
    var sent = WinHttpSendRequest(request, headers, DWORD(-1), nil, 0, 0, DWORD_PTR(0)) != 0
    if not sent and GetLastError() == ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:   # a daemon that asks for a client cert
      discard WinHttpSetOption(request, WINHTTP_OPTION_CLIENT_CERT_CONTEXT, nil, DWORD(0))
      sent = WinHttpSendRequest(request, headers, DWORD(-1), nil, 0, 0, DWORD_PTR(0)) != 0
    sent and WinHttpReceiveResponse(request, nil) != 0

  proc readEvents(s: ptr PushShared, request: HINTERNET, afterId: var int64) =
    ## Signals `event` for each announcement until the stream ends.
    var pending = ""
    while not s.stop.load:
      var available: DWORD = 0
      if WinHttpQueryDataAvailable(request, addr available) == 0 or available == 0: break   # closed, timed out, cancelled
      var chunk = newString(int(available))
      var got: DWORD = 0
      if WinHttpReadData(request, addr chunk[0], available, addr got) == 0 or got == 0: break
      chunk.setLen(int(got))
      if scanEvents(pending, chunk, afterId): discard SetEvent(s.event)

  proc sendStream(request: HINTERNET, args: PushArgs, tls: bool): bool =
    ## Sends the stream request; false unless the daemon answers 200 (401, 404 of an older daemon, ...: try again later).
    discard WinHttpSetTimeouts(request, ConnectTimeoutMs, ConnectTimeoutMs, ConnectTimeoutMs, ReceiveTimeoutMs)
    if args.insecure and tls:
      var flags = IgnoreCertErrors
      discard WinHttpSetOption(request, WINHTTP_OPTION_SECURITY_FLAGS, addr flags, DWORD(sizeof(flags)))
    sendStreamRequest(request, args.token) and request.statusCode == 200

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
    var stopped = false
    withLock s.lock:
      stopped = s.stop.load
      if stopped: discard WinHttpCloseHandle(request)
      else: s.request = request
    defer:
      withLock s.lock:
        if s.request != nil:
          discard WinHttpCloseHandle(s.request)
          s.request = nil
    if not stopped:
      result = sendStream(request, args, tls)
      if result:
        s.connected.store(true)
        s.readEvents(request, afterId)

  proc pushMain(args: PushArgs) {.thread.} =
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
