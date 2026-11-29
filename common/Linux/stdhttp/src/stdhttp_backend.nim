## Synchronous HTTP(S) GET/POST on top of std/httpclient, the Linux transport
## backend of feedcore (compile with -d:ssl). feedcore/http imports this module
## by name on non-Windows targets, so the program puts it on the path (nim.cfg).
## Same surface as common/Windows/winhttp (httpGet, httpPostJson) so feedcore/fetcher
## and the shared newsboard code are backend-agnostic.

import std/[httpclient, strutils, tables, net, uri, monotimes, times, posix, openssl]
import feedcore/[compression, httptypes]

export httptypes

const
  DefaultUserAgent* = "feedcore/1.0"
  MaxRedirects = 5

type
  HttpSession* = ref object
    userAgent: string
    proxy: string
    verifyContext, noVerifyContext: SslContext

proc openSession*(userAgent: string = DefaultUserAgent, proxy: string = ""): HttpSession =
  ## std/httpclient has no reusable session handle; this carries the
  ## settings and the TLS contexts (created on first use, freed by closeSession). `proxy` "" = no proxy, else "host:port" or a full URL.
  HttpSession(userAgent: if userAgent.len > 0: userAgent else: DefaultUserAgent,
              proxy: proxy.strip())

proc closeSession*(session: HttpSession) =
  for tlsContext in [session.verifyContext, session.noVerifyContext]:
    if tlsContext != nil: tlsContext.destroyContext()
  session.verifyContext = nil
  session.noVerifyContext = nil

proc proxyUrl(proxy: string): string =
  if proxy.len == 0: ""
  elif "://" in proxy: proxy
  else: "http://" & proxy

proc SSL_CTX_set_info_callback(ctx: SslCtx, cb: proc (ssl: SslPtr, where, ret: cint) {.cdecl.})
  {.cdecl, dynlib: DLLSSLName, importc.}
proc SSL_get_fd(ssl: SslPtr): cint {.cdecl, dynlib: DLLSSLName, importc.}

var handshakeTimeoutMs {.threadvar.}: int   # set by send() on the thread that then runs the handshake

proc onTlsInfo(ssl: SslPtr, where, ret: cint) {.cdecl.} =
  ## std/httpclient runs the TLS handshake on a blocking socket with no timeout: a server that accepts the
  ## connection and then stays silent hung a fetch worker (and with it every later fetch) for good.
  ## SO_RCVTIMEO/SO_SNDTIMEO make the handshake's read fail instead; httpclient times the body reads itself.
  const SSL_CB_HANDSHAKE_START = 0x10
  if (where and SSL_CB_HANDSHAKE_START) == 0 or handshakeTimeoutMs <= 0: return
  let fd = SSL_get_fd(ssl)
  if fd < 0: return
  var tv = Timeval(tv_sec: posix.Time(handshakeTimeoutMs div 1000), tv_usec: Suseconds((handshakeTimeoutMs mod 1000) * 1000))
  discard setsockopt(SocketHandle(fd), SOL_SOCKET, SO_RCVTIMEO, addr tv, SockLen(sizeof(tv)))
  discard setsockopt(SocketHandle(fd), SOL_SOCKET, SO_SNDTIMEO, addr tv, SockLen(sizeof(tv)))

proc newTlsContext(verifyMode: SslCVerifyMode): SslContext =
  result = newContext(verifyMode = verifyMode)
  SSL_CTX_set_info_callback(result.context, onTlsInfo)

proc sslContext(session: HttpSession, ignoreCertErrors: bool): SslContext =
  ## Built on first use and kept for the session: loading the CA store is costly.
  if ignoreCertErrors:
    if session.noVerifyContext == nil: session.noVerifyContext = newTlsContext(CVerifyNone)
    session.noVerifyContext
  else:
    if session.verifyContext == nil: session.verifyContext = newTlsContext(CVerifyPeer)
    session.verifyContext

proc send(session: HttpSession, verb: HttpMethod, url: string, timeoutMs: int, headers: HttpHeaders,
          body: string, ignoreCertErrors: bool): HttpResponse =
  for headerName, headerValues in headers.table:
    for headerValue in headerValues:
      if headerValue.find({'\r', '\n', '\0'}) >= 0:
        raise newException(TransportError, "invalid control character in request header")
  # std/httpclient (2.2 / 2.4) reads a body for a 304 too and, without Content-Length, until the connection closes: a
  # keep-alive server (Caddy) left every conditional GET hanging into "recv timed out". Each request has its own client.
  if not headers.hasKey("Connection"): headers["Connection"] = "close"
  let clientProxy = if session.proxy.len > 0: newProxy(proxyUrl(session.proxy)) else: nil
  let client = newHttpClient(userAgent = session.userAgent, maxRedirects = 0, sslContext = sslContext(session, ignoreCertErrors),
                             timeout = timeoutMs, proxy = clientProxy, headers = headers)
  defer: client.close()
  handshakeTimeoutMs = timeoutMs
  # std/httpclient only times single socket operations: the progress callback (called as data arrives)
  # also enforces a total deadline against slow-drip servers and the size cap while the body is read
  let startedAt = getMonoTime()
  let totalDeadlineMs = if timeoutMs > 0: int64(timeoutMs) * 2 else: 0'i64
  client.onProgressChanged = proc (totalBytes, receivedBytes, bytesPerSecond: BiggestInt) {.closure, gcsafe.} =
    if receivedBytes > MaxResponseBytes: raise newException(TransportError, "response too large")
    if totalDeadlineMs > 0 and (getMonoTime() - startedAt).inMilliseconds > totalDeadlineMs:
      raise newException(TransportError, "request took too long")
  try:
    # redirects are followed here (not by std/httpclient) to learn whether the whole chain was permanent
    var currentUrl = url
    var currentVerb = verb
    var currentBody = body
    var redirectCount = 0
    var allHopsPermanent = true
    var permanentRedirectUrl = ""   # where the leading run of 301/308 hops ended
    var response: Response
    while true:
      response = client.request(currentUrl, currentVerb, currentBody)
      let hopStatusCode = response.code.int
      if hopStatusCode notin [301, 302, 303, 307, 308] or not response.headers.hasKey("location"): break
      if redirectCount >= MaxRedirects: raise newException(TransportError, "too many redirects")
      inc redirectCount
      if hopStatusCode notin [301, 308]: allHopsPermanent = false
      let nextUrl = $combine(parseUri(currentUrl), parseUri($response.headers["location"]))
      if not (nextUrl.startsWith("http://") or nextUrl.startsWith("https://")):
        raise newException(TransportError, "redirect to an unsupported address")
      currentUrl = nextUrl
      if allHopsPermanent: permanentRedirectUrl = nextUrl
      if hopStatusCode == 303 or (hopStatusCode in [301, 302] and currentVerb in [HttpPost, HttpPatch]):
        currentVerb = HttpGet
        currentBody = ""
    var lowercasedHeaders = initTable[string, string]()
    for headerName, headerValues in response.headers.table:
      lowercasedHeaders[headerName.toLowerAscii()] = headerValues[^1]
    let statusCode = response.code.int
    if response.body.len > MaxResponseBytes:
      raise newException(TransportError, "response too large")
    var responseBody = ""
    if statusCode != 304:
      responseBody = decompressBody(response.body, lowercasedHeaders.getOrDefault("content-encoding", ""))
    HttpResponse(statusCode: statusCode, headers: lowercasedHeaders, body: responseBody,
                 permanentUrl: if statusCode in [200, 304]: permanentRedirectUrl else: "")
  except TransportError as err:
    raise err
  except CatchableError as err:
    raise newException(TransportError, err.msg.splitLines()[0])

proc httpGet*(session: HttpSession, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = "", maxBodyBytes = 0): HttpResponse =
  ## Raises TransportError ONLY on a transport-level failure. Sends
  ## If-None-Match/If-Modified-Since only for non-empty arguments. The body
  ## comes back decompressed, like the WinHTTP backend. `maxBodyBytes` > 0: only that much of the body is returned
  ## (std/httpclient reads it whole first; WinHTTP stops reading there).
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br"})
  if etag.len > 0: headers["If-None-Match"] = etag
  if lastModified.len > 0: headers["If-Modified-Since"] = lastModified
  result = send(session, HttpGet, url, timeoutMs, headers, "", false)
  if maxBodyBytes > 0 and result.body.len > maxBodyBytes: result.body.setLen(maxBodyBytes)

proc httpPostJson*(session: HttpSession, url: string, timeoutMs: int, jsonBody: string,
                   bearerToken: string = "", ignoreCertErrors = false,
                   extraHeaders: openArray[(string, string)] = []): HttpResponse =
  ## POSTs `jsonBody` as application/json (optionally with an Authorization: Bearer header and further headers).
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br", "Content-Type": "application/json"})
  if bearerToken.len > 0: headers["Authorization"] = "Bearer " & bearerToken
  for (headerName, headerValue) in extraHeaders:
    let trimmedName = headerName.strip
    if trimmedName.len > 0: headers[trimmedName] = headerValue.strip
  send(session, HttpPost, url, timeoutMs, headers, jsonBody, ignoreCertErrors)

proc httpRequest*(session: HttpSession, verb, url: string, timeoutMs: int, etag: string = "",
                  lastModified: string = "", extraHeaders: seq[string] = @[], reqBody: string = "",
                  ignoreCertErrors = false, manualRedirects = false): HttpResponse =
  ## The general request of the WinHTTP backend (same name and parameters): any verb, "Name: value" header lines, a body.
  ## `manualRedirects` is ignored (redirects are followed here, up to 5).
  discard manualRedirects
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br"})
  if etag.len > 0: headers["If-None-Match"] = etag
  if lastModified.len > 0: headers["If-Modified-Since"] = lastModified
  for line in extraHeaders:
    let colonPos = line.find(':')
    if colonPos > 0: headers[line[0 ..< colonPos].strip] = line[colonPos + 1 .. ^1].strip
  let httpMethod = case verb.toUpperAscii
    of "POST": HttpPost
    of "PUT": HttpPut
    of "DELETE": HttpDelete
    of "HEAD": HttpHead
    else: HttpGet
  send(session, httpMethod, url, timeoutMs, headers, reqBody, ignoreCertErrors)
