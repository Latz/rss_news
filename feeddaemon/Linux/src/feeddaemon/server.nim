## Both front doors on one async loop (the handlers only do short SQLite calls):
##   Unix socket  $XDG_RUNTIME_DIR/feeddaemon.sock, mode 0600. One JSON request per line, one JSON
##                line back. {"action":"watch","app_id":..,"after_id":..} keeps the connection open and
##                pushes {"event":"new_articles",...} lines.
##   HTTP         POST /rpc     same JSON actions, `Authorization: Bearer <token>` selects the app
##                GET  /events  Server-Sent Events push, `?after_id=N` or Last-Event-ID resumes
##                GET  /health  unauthenticated liveness
## HTTP is plain on loopback; with a cert + key (feeddaemon cert create) it serves HTTPS and may bind to the LAN.
import std/[asyncdispatch, asyncnet, json, os, strutils, uri, posix, net, times, tables, monotimes]
import ./[common, registry, feedstore, api]

const
  MaxRequestBytes = 1024 * 1024
  MaxHeaderLines = 64
  ReadTimeoutMs = 10_000
  HeartbeatMs = 30_000
  FailLogEveryS = 60.0
  MaxHttpConns = 256   # open HTTP connections, push streams included; more are answered 503

var lastFailLog: Table[string, float] # client ip -> time of its last logged connection failure
var activeHttp = 0                    # open HTTP connections (single-threaded async loop, no lock needed)

proc peerIp(c: AsyncSocket): string =
  try: c.getPeerAddr()[0] except CatchableError: "?"

proc logConnFailure(ip, msg: string, rejected = false) =
  ## One line per client per minute, so a scanner cannot flood the log.
  let t = epochTime()
  if t - lastFailLog.getOrDefault(ip, 0.0) < FailLogEveryS: return
  lastFailLog[ip] = t
  if lastFailLog.len > 1000: lastFailLog.clear()
  logLine((if rejected: "rejected request from " & ip & ": " else: "connection from " & ip & " failed: ") & msg, lvWarn)

type Streamer = proc(event: JsonNode): Future[void] {.closure, gcsafe.}

# -- Push stream (shared by the socket and SSE) --------------------------------------------

var dataWaiters {.threadvar.}: seq[Future[void]] # push streams waiting for news; completed by the dataFd callback

proc startDataPump() =
  ## Completes the waiting push streams when the scheduler rings dataFd (bumpData), so an idle stream costs no polling.
  register(AsyncFD(dataFd))
  addRead(AsyncFD(dataFd), proc (fd: AsyncFD): bool {.closure, gcsafe.} =
    drainFd(dataFd)
    let ws = move dataWaiters
    for f in ws:
      if not f.finished: f.complete()
    false)

proc watchLoop(label: string, appId: string, afterId: int64, send: Streamer, heartbeat: proc(): Future[void] {.closure, gcsafe.}) {.async.} =
  var last = afterId
  var gen = -1
  var lastBeat = getMonoTime()
  while not stopping():
    let g = dataGeneration()
    if g != gen:
      gen = g
      let (count, maxId) = storeNewSince(appId, last)
      if count > 0:
        await send(%*{"event": "new_articles", "count": count, "latest_id": maxId, "after_id": last})
        logLine(label & ": push new_articles count=" & $count & " latest_id=" & $maxId)
        last = maxId
        lastBeat = getMonoTime()
    # nothing between this check and the registration can run the dataFd callback, so no bump is lost
    if dataGeneration() != gen: continue
    let left = HeartbeatMs - int((getMonoTime() - lastBeat).inMilliseconds)
    if left > 0:
      let waiter = newFuture[void]("watchLoop")
      dataWaiters.add waiter
      if not await withTimeout(waiter, left):
        let i = dataWaiters.find(waiter)
        if i >= 0: dataWaiters.delete(i)
    if (getMonoTime() - lastBeat).inMilliseconds >= HeartbeatMs:
      lastBeat = getMonoTime()
      await heartbeat()

# -- Unix socket ---------------------------------------------------------------------------------

proc serveUnix(c: AsyncSocket) {.async.} =
  var label = ""
  var started = 0.0
  try:
    let lineFut = c.recvLine(maxLength = MaxRequestBytes)
    if not await withTimeout(lineFut, ReadTimeoutMs): return
    let line = lineFut.read()
    var resp: JsonNode
    try:
      let req = parseJson(line)
      if req.kind == JObject and req{"action"}.getStr() == "watch":
        let appId = req{"app_id"}.getStr()
        if appInterval(appId) < 0:
          await c.send($fail("unknown app_id (register first)") & "\n")
          return
        await c.send($(%*{"ok": true}) & "\n")
        label = appId & "@unix"
        started = epochTime()
        logLine(label & ": push stream opened")
        let after = if kindOf(req{"after_id"}) == JInt: req["after_id"].getBiggestInt() else: storeCursor(appId).acked
        await watchLoop(label, appId, after,
                        proc(e: JsonNode): Future[void] = c.send($e & "\n"),
                        proc(): Future[void] = c.send("\n"))
        return
      resp = handle(req, req{"app_id"}.getStr(), remote = false)
    except JsonParsingError, ValueError: resp = fail("request is not valid JSON")
    except CatchableError as e:
      logLine("request failed: " & e.msg, lvError)
      resp = fail("internal error")
    await c.send($resp & "\n")
  except CatchableError: discard # client went away
  finally:
    if label.len > 0: logLine(label & ": push stream closed after " & $int(epochTime() - started) & " s")
    c.close()

proc runUnix(path: string) {.async.} =
  removeFile(path)
  let s = newAsyncSocket(Domain.AF_UNIX, SockType.SOCK_STREAM, Protocol.IPPROTO_IP)
  s.bindUnix(path)
  discard chmod(path.cstring, 0o600)
  s.listen()
  logLine("listening on unix:" & path)
  while true: asyncCheck serveUnix(await s.accept())

# -- HTTP -----------------------------------------------------------------------------------------

type Request = object
  meth, target, path, query: string
  headers: seq[(string, string)]
  body: string

proc header(r: Request, name: string): string =
  for (k, v) in r.headers:
    if cmpIgnoreCase(k, name) == 0: return v

proc reply(c: AsyncSocket, code: int, reason: string, body: string, ctype = "application/json") {.async.} =
  await c.send("HTTP/1.1 " & $code & " " & reason & "\r\nContent-Type: " & ctype &
               "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)

proc readRequest(c: AsyncSocket): Future[Request] {.async.} =
  let first = await c.recvLine(maxLength = 8192)
  let parts = first.split(' ')
  if first.len == 0:
    raise newException(ValueError, "closed without sending a request (a TLS client that rejects the certificate does this after the handshake)")
  if parts.len != 3:
    raise newException(ValueError, "bad request line: " & escape(first[0 ..< min(first.len, 40)]))
  result.meth = parts[0]
  result.target = parts[1]
  let u = parseUri(result.target)
  result.path = u.path
  result.query = u.query
  var contentLen = 0
  for _ in 0 ..< MaxHeaderLines:
    let l = await c.recvLine(maxLength = 8192)
    if l.len == 0 or l == "\r\L": break
    let i = l.find(':')
    if i <= 0: continue
    result.headers.add (l[0 ..< i].strip(), l[i + 1 .. ^1].strip())
  let cl = result.header("Content-Length")
  if cl.len > 0: contentLen = parseInt(cl)
  if contentLen < 0 or contentLen > MaxRequestBytes: raise newException(ValueError, "body too large")
  if contentLen > 0: result.body = await c.recv(contentLen)

proc bearerApp(r: Request): string =
  let h = r.header("Authorization")
  if h.len > 7 and h[0 ..< 7].toLowerAscii == "bearer ": appForToken(h[7 .. ^1].strip())
  else: ""

proc serveHttp(c: AsyncSocket) {.async.} =
  let ip = peerIp(c)
  if activeHttp >= MaxHttpConns:
    logConnFailure(ip, "too many open connections (" & $MaxHttpConns & ")", rejected = true)
    try: await c.reply(503, "Service Unavailable", $fail("too many connections"))
    except CatchableError: discard
    c.close()
    return
  inc activeHttp
  var label = ""
  var started = 0.0
  try:
    let rf = readRequest(c)
    if not await withTimeout(rf, ReadTimeoutMs):
      logConnFailure(ip, "no request within " & $(ReadTimeoutMs div 1000) & " s")
      return
    let r = rf.read()
    if r.meth == "GET" and r.path == "/health":
      await c.reply(200, "OK", $(%*{"ok": true, "service": ServiceName}))
      return
    let appId = r.bearerApp()
    if appId.len == 0:
      logConnFailure(ip, "missing or invalid token (" & r.meth & " " & r.path & ")", rejected = true)
      await c.reply(401, "Unauthorized", $fail("missing or invalid bearer token"))
      return
    if r.meth == "POST" and r.path == "/rpc":
      var resp: JsonNode
      try: resp = handle(parseJson(r.body), appId, remote = true)
      except JsonParsingError, ValueError: resp = fail("request is not valid JSON")
      except CatchableError as e:
        logLine("request failed: " & e.msg, lvError)
        resp = fail("internal error")
      await c.reply(200, "OK", $resp)
    elif r.meth == "GET" and r.path == "/events":
      var after = storeCursor(appId).acked
      for (k, v) in decodeQuery(r.query):
        if k == "after_id": after = parseBiggestInt(v)
      let lastId = r.header("Last-Event-ID")
      if lastId.len > 0: after = max(after, parseBiggestInt(lastId))
      await c.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n" &
                   "Connection: close\r\nX-Accel-Buffering: no\r\n\r\nretry: 5000\n\n")
      label = appId & "@" & ip
      started = epochTime()
      logLine(label & ": push stream opened")
      await watchLoop(label, appId, after,
                      proc(e: JsonNode): Future[void] =
                        c.send("event: new_articles\nid: " & $e["latest_id"].getBiggestInt() & "\ndata: " & $e & "\n\n"),
                      proc(): Future[void] = c.send(": ping\n\n"))
    else:
      await c.reply(404, "Not Found", $fail("not found"))
  except CatchableError as e:
    # client went away (also the normal end of a push stream), or sent garbage
    if label.len == 0: logConnFailure(ip, e.msg)
    try: await c.reply(400, "Bad Request", $fail(e.msg))
    except CatchableError: discard
  finally:
    dec activeHttp
    if label.len > 0: logLine(label & ": push stream closed after " & $int(epochTime() - started) & " s")
    c.close()

proc runHttp(host: string, port: int, certFile, keyFile: string) {.async.} =
  let ctx = if certFile.len > 0: newContext(certFile = certFile, keyFile = keyFile) else: nil
  let s = newAsyncSocket()
  s.setSockOpt(OptReuseAddr, true)
  s.bindAddr(Port(port), host)
  s.listen()
  logLine("listening on " & (if ctx != nil: "https://" else: "http://") & host & ":" & $port)
  while true:
    let c = await s.accept()
    if ctx != nil: ctx.wrapConnectedSocket(c, handshakeAsServer) # handshake happens on first read; failures end in serveHttp's except
    asyncCheck serveHttp(c)

# -- Entry ---------------------------------------------------------------------------------------

proc runServers*(unixPath, httpHost: string, httpPort: int, certFile = "", keyFile = "") =
  ## Blocks until a stop is requested.
  startDataPump()
  asyncCheck runUnix(unixPath)
  if httpPort > 0: asyncCheck runHttp(httpHost, httpPort, certFile, keyFile)
  sdNotify("READY=1") # both listeners are bound here: a failed bind would already have raised from asyncCheck
  let beatMs = watchdogIntervalMs()
  if beatMs > 0:
    addTimer(beatMs, false, proc (fd: AsyncFD): bool {.closure, gcsafe.} =
      if schedulerHealthy(): sdNotify("WATCHDOG=1")
      else: logLine("watchdog: scheduler has been busy too long, withholding the ping", lvError)
      false)
  # wake on stop through its eventfd instead of polling for the flag
  register(AsyncFD(stopFdValue()))
  addRead(AsyncFD(stopFdValue()), proc (fd: AsyncFD): bool {.closure, gcsafe.} = true)
  while not stopping():
    poll(-1)
  removeFile(unixPath)
