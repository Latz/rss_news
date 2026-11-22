## Both front doors on one async loop (the handlers only do short SQLite calls):
##   Unix socket  $XDG_RUNTIME_DIR/feeddaemon.sock, mode 0600. One JSON request per line, one JSON
##                line back. {"action":"watch","app_id":..,"after_id":..} keeps the connection open and
##                pushes {"event":"new_articles",...} lines.
##   HTTP         POST /rpc     same JSON actions, `Authorization: Bearer <token>` selects the app
##                GET  /events  Server-Sent Events push, `?after_id=N` or Last-Event-ID resumes
##                GET  /health  unauthenticated liveness
##                POST /rpc without a token answers only pair_request / pair_poll (see pairing.nim)
## HTTP is plain on loopback; with a cert + key (feeddaemon cert create) it serves HTTPS and may bind to the LAN.
## An optional second listener ("http_plain") serves plain HTTP alongside, for clients without TLS.
import std/[threadpool, asyncdispatch, asyncnet, json, os, strutils, uri, posix, net, times, tables, monotimes]
import feedcore/feedcheck
import ./[common, registry, feedstore, api]

const
  MaxRequestBytes = 4 * 1024 * 1024   # set_feeds with MaxFeedsPerApp (5000) feeds is ~1 MB
  MaxHeaderLines = 64
  ReadTimeoutMs = 10_000
  HeartbeatMs = 30_000
  FailLogEveryS = 60.0
  MaxHttpConns = 256   # open HTTP connections, push streams included; more are answered 503

var lastFailLog: Table[string, float] # client ip -> time of its last logged connection failure
var lastPairAt: Table[string, float]  # client ip -> time of its last pairing request
const PairEveryS = 5.0                 # a client may ask for pairing this often (the user answers by hand anyway)
var activeHttp = 0                    # open HTTP connections (single-threaded async loop, no lock needed)

proc peerIp(client: AsyncSocket): string =
  try: client.getPeerAddr()[0] except CatchableError: "?"

proc logConnFailure(clientIp, message: string, rejected = false) =
  ## One line per client per minute, so a scanner cannot flood the log.
  let nowSeconds = epochTime()
  if nowSeconds - lastFailLog.getOrDefault(clientIp, 0.0) < FailLogEveryS: return
  lastFailLog[clientIp] = nowSeconds
  if lastFailLog.len > 1000: lastFailLog.clear()
  logLine((if rejected: "rejected request from " & clientIp & ": " else: "connection from " & clientIp & " failed: ") & message, lvWarn)

type Streamer = proc(event: JsonNode): Future[void] {.closure, gcsafe.}

# -- Push stream (shared by the socket and SSE) --------------------------------------------

var dataWaiters {.threadvar.}: seq[Future[void]] # push streams waiting for news; completed by the dataFd callback

proc startDataPump() =
  ## Completes the waiting push streams when the scheduler rings dataFd (bumpData), so an idle stream costs no polling.
  register(AsyncFD(dataFd))
  addRead(AsyncFD(dataFd), proc (asyncFd: AsyncFD): bool {.closure, gcsafe.} =
    drainFd(dataFd)
    let waitingFutures = move dataWaiters
    for waiter in waitingFutures:
      if not waiter.finished: waiter.complete()
    false)

proc watchLoop(label: string, appId: string, afterId: int64, send: Streamer, heartbeat: proc(): Future[void] {.closure, gcsafe.}) {.async.} =
  var lastSeenId = afterId
  var knownGeneration = -1
  var lastBeatAt = getMonoTime()
  while not stopping():
    let currentGeneration = dataGeneration()
    if currentGeneration != knownGeneration:
      knownGeneration = currentGeneration
      let (count, maxId) = storeNewSince(appId, lastSeenId)
      if count > 0:
        await send(%*{"event": "new_articles", "count": count, "latest_id": maxId, "after_id": lastSeenId})
        logLine(label & ": push new_articles count=" & $count & " latest_id=" & $maxId)
        lastSeenId = maxId
        lastBeatAt = getMonoTime()
    # nothing between this check and the registration can run the dataFd callback, so no bump is lost
    if dataGeneration() != knownGeneration: continue
    let msUntilHeartbeat = HeartbeatMs - int((getMonoTime() - lastBeatAt).inMilliseconds)
    if msUntilHeartbeat > 0:
      let waiter = newFuture[void]("watchLoop")
      dataWaiters.add waiter
      if not await withTimeout(waiter, msUntilHeartbeat):
        let waiterIndex = dataWaiters.find(waiter)
        if waiterIndex >= 0: dataWaiters.delete(waiterIndex)
    if (getMonoTime() - lastBeatAt).inMilliseconds >= HeartbeatMs:
      lastBeatAt = getMonoTime()
      await heartbeat()

# -- Unix socket ---------------------------------------------------------------------------------

proc serveUnix(connection: AsyncSocket) {.async.} =
  var label = ""
  var streamStartedAt = 0.0
  try:
    let requestLineFuture = connection.recvLine(maxLength = MaxRequestBytes)
    if not await withTimeout(requestLineFuture, ReadTimeoutMs): return
    let line = requestLineFuture.read()
    var response: JsonNode
    try:
      let request = parseJson(line)
      if request.kind == JObject and request{"action"}.getStr() == "watch":
        let appId = request{"app_id"}.getStr()
        if appInterval(appId) < 0:
          await connection.send($fail("unknown app_id (register first)", "not_found") & "\n")
          return
        await connection.send($(%*{"ok": true}) & "\n")
        label = appId & "@unix"
        streamStartedAt = epochTime()
        logLine(label & ": push stream opened")
        let afterId = if kindOf(request{"after_id"}) == JInt: request["after_id"].getBiggestInt() else: storeCursor(appId).acked
        await watchLoop(label, appId, afterId,
                        proc(event: JsonNode): Future[void] = connection.send($event & "\n"),
                        proc(): Future[void] = connection.send("\n"))
        return
      response = handle(request, request{"app_id"}.getStr(), remote = false)
    except JsonParsingError, ValueError: response = fail("request is not valid JSON")
    except CatchableError as error:
      logLine("request failed: " & error.msg, lvError)
      response = fail("internal error", "internal")
    await connection.send($response & "\n")
  except CatchableError: discard # client went away
  finally:
    if label.len > 0: logLine(label & ": push stream closed after " & $int(epochTime() - streamStartedAt) & " s")
    connection.close()

proc runUnix(path: string) {.async.} =
  removeFile(path)
  let listener = newAsyncSocket(Domain.AF_UNIX, SockType.SOCK_STREAM, Protocol.IPPROTO_IP)
  listener.bindUnix(path)
  discard chmod(path.cstring, 0o600)
  listener.listen()
  logLine("listening on unix:" & path)
  while true: asyncCheck serveUnix(await listener.accept())

# -- HTTP -----------------------------------------------------------------------------------------

type Request = object
  httpMethod, target, path, query: string
  headers: seq[(string, string)]
  body: string

proc header(request: Request, name: string): string =
  for (headerName, headerValue) in request.headers:
    if cmpIgnoreCase(headerName, name) == 0: return headerValue

proc reply(connection: AsyncSocket, statusCode: int, reason: string, body: string, contentType = "application/json") {.async.} =
  await connection.send("HTTP/1.1 " & $statusCode & " " & reason & "\r\nContent-Type: " & contentType &
               "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)

proc readRequest(connection: AsyncSocket): Future[Request] {.async.} =
  let requestLine = await connection.recvLine(maxLength = 8192)
  let parts = requestLine.split(' ')
  if requestLine.len == 0:
    raise newException(ValueError, "closed without sending a request (a TLS client that rejects the certificate does this after the handshake)")
  if parts.len != 3:
    raise newException(ValueError, "bad request line: " & escape(requestLine[0 ..< min(requestLine.len, 40)]))
  result.httpMethod = parts[0]
  result.target = parts[1]
  let requestUri = parseUri(result.target)
  result.path = requestUri.path
  result.query = requestUri.query
  var contentLength = 0
  for _ in 0 ..< MaxHeaderLines:
    let headerLine = await connection.recvLine(maxLength = 8192)
    if headerLine.len == 0 or headerLine == "\r\L": break
    let colonPos = headerLine.find(':')
    if colonPos <= 0: continue
    result.headers.add (headerLine[0 ..< colonPos].strip(), headerLine[colonPos + 1 .. ^1].strip())
  let contentLengthHeader = result.header("Content-Length")
  if contentLengthHeader.len > 0: contentLength = parseInt(contentLengthHeader)
  if contentLength < 0 or contentLength > MaxRequestBytes: raise newException(ValueError, "body too large")
  if contentLength > 0: result.body = await connection.recv(contentLength)

proc bearerApp(request: Request): string =
  let authorization = request.header("Authorization")
  if authorization.len > 7 and authorization[0 ..< 7].toLowerAscii == "bearer ": appForToken(authorization[7 .. ^1].strip())
  else: ""

proc serveHttp(connection: AsyncSocket) {.async.} =
  let clientIp = peerIp(connection)
  if activeHttp >= MaxHttpConns:
    logConnFailure(clientIp, "too many open connections (" & $MaxHttpConns & ")", rejected = true)
    try: await connection.reply(503, "Service Unavailable", $fail("too many connections", "busy"))
    except CatchableError: discard
    connection.close()
    return
  inc activeHttp
  var label = ""
  var streamStartedAt = 0.0
  try:
    let requestFuture = readRequest(connection)
    if not await withTimeout(requestFuture, ReadTimeoutMs):
      logConnFailure(clientIp, "no request within " & $(ReadTimeoutMs div 1000) & " s")
      return
    let request = requestFuture.read()
    if request.httpMethod == "GET" and request.path == "/health":
      await connection.reply(200, "OK", $(%*{"ok": true, "service": ServiceName}))
      return
    let appId = request.bearerApp()
    if appId.len == 0 and request.httpMethod == "POST" and request.path == "/rpc":
      let body = try: parseJson(request.body) except CatchableError: nil
      if body != nil and body.kind == JObject and body{"action"}.getStr() in PairActions:
        if body{"action"}.getStr() == "pair_request":
          let nowSeconds = epochTime()
          if nowSeconds - lastPairAt.getOrDefault(clientIp, 0.0) < PairEveryS:
            await connection.reply(429, "Too Many Requests", $fail("wait a few seconds before asking again", "rate_limited"))
            return
          lastPairAt[clientIp] = nowSeconds
          if lastPairAt.len > 1000: lastPairAt.clear()
        await connection.reply(200, "OK", $handlePair(body, clientIp))
        return
    if appId.len == 0:
      logConnFailure(clientIp, "missing or invalid token (" & request.httpMethod & " " & request.path & ")", rejected = true)
      await connection.reply(401, "Unauthorized", $fail("missing or invalid bearer token", "unauthorized"))
      return
    if request.httpMethod == "POST" and request.path == "/rpc":
      var response: JsonNode
      try:
        let rpcRequest = parseJson(request.body)
        if rpcRequest{"action"}.getStr() == "check_feed" and (appId != MonitorAppId or rpcRequest{"app_id"}.getStr().len > 0):
          # the fetch takes seconds: on a thread, so the loop keeps serving everybody else
          let target = checkFeedUrl(rpcRequest, appId, remote = true)
          if target.error.len > 0: response = fail(target.error, "not_found")
          else:
            let report = spawn checkReport(target.url, CheckTimeoutMs, UserAgent)
            while not report.isReady: await sleepAsync(50)
            response = %*{"ok": true, "report": ^report}
        else: response = handle(rpcRequest, appId, remote = true)
      except JsonParsingError, ValueError: response = fail("request is not valid JSON")
      except CatchableError as error:
        logLine("request failed: " & error.msg, lvError)
        response = fail("internal error", "internal")
      await connection.reply(200, "OK", $response)
    elif request.httpMethod == "GET" and request.path == "/events" and appId != MonitorAppId:  # a monitor token has no articles
      var afterId = storeCursor(appId).acked
      for (paramName, paramValue) in decodeQuery(request.query):
        if paramName == "after_id": afterId = parseBiggestInt(paramValue)
      let lastEventId = request.header("Last-Event-ID")
      if lastEventId.len > 0: afterId = max(afterId, parseBiggestInt(lastEventId))
      await connection.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\n" &
                   "Connection: close\r\nX-Accel-Buffering: no\r\n\r\nretry: 5000\n\n")
      label = appId & "@" & clientIp
      streamStartedAt = epochTime()
      logLine(label & ": push stream opened")
      await watchLoop(label, appId, afterId,
                      proc(event: JsonNode): Future[void] =
                        connection.send("event: new_articles\nid: " & $event["latest_id"].getBiggestInt() & "\ndata: " & $event & "\n\n"),
                      proc(): Future[void] = connection.send(": ping\n\n"))
    else:
      await connection.reply(404, "Not Found", $fail("not found", "not_found"))
  except CatchableError as error:
    # client went away (also the normal end of a push stream), or sent garbage
    if label.len == 0: logConnFailure(clientIp, error.msg)
    try: await connection.reply(400, "Bad Request", $fail(error.msg))
    except CatchableError: discard
  finally:
    dec activeHttp
    if label.len > 0: logLine(label & ": push stream closed after " & $int(epochTime() - streamStartedAt) & " s")
    connection.close()

proc runHttp(host: string, port: int, certFile, keyFile: string) {.async.} =
  let tlsContext = if certFile.len > 0: newContext(certFile = certFile, keyFile = keyFile) else: nil
  let listener = newAsyncSocket()
  listener.setSockOpt(OptReuseAddr, true)
  listener.bindAddr(Port(port), host)
  listener.listen()
  logLine("listening on " & (if tlsContext != nil: "https://" else: "http://") & host & ":" & $port)
  while true:
    let connection = await listener.accept()
    if tlsContext != nil: tlsContext.wrapConnectedSocket(connection, handshakeAsServer) # handshake happens on first read; failures end in serveHttp's except
    asyncCheck serveHttp(connection)

# -- Entry ---------------------------------------------------------------------------------------

proc runServers*(unixPath, httpHost: string, httpPort: int, certFile = "", keyFile = "", plainHost = "", plainPort = 0) =
  ## Blocks until a stop is requested. plainPort > 0 adds an unencrypted HTTP listener next to the (maybe TLS) one.
  startDataPump()
  asyncCheck runUnix(unixPath)
  if httpPort > 0: asyncCheck runHttp(httpHost, httpPort, certFile, keyFile)
  if plainPort > 0: asyncCheck runHttp(plainHost, plainPort, "", "")
  sdNotify("READY=1") # both listeners are bound here: a failed bind would already have raised from asyncCheck
  let watchdogBeatMs = watchdogIntervalMs()
  if watchdogBeatMs > 0:
    addTimer(watchdogBeatMs, false, proc (asyncFd: AsyncFD): bool {.closure, gcsafe.} =
      if schedulerHealthy(): sdNotify("WATCHDOG=1")
      else: logLine("watchdog: scheduler has been busy too long, withholding the ping", lvError)
      false)
  # wake on stop through its eventfd instead of polling for the flag
  register(AsyncFD(stopFdValue()))
  addRead(AsyncFD(stopFdValue()), proc (asyncFd: AsyncFD): bool {.closure, gcsafe.} = true)
  while not stopping():
    poll(-1)
  removeFile(unixPath)
