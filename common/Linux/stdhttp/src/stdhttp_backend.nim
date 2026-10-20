## Synchronous HTTP(S) GET/POST on top of std/httpclient, the Linux transport
## backend of feedcore (compile with -d:ssl). feedcore/http imports this module
## by name on non-Windows targets, so the program puts it on the path (nim.cfg).
## Same surface as common/Windows/winhttp (httpGet, httpPostJson) so feedcore/fetcher
## and the shared newsboard code are backend-agnostic.

import std/[httpclient, strutils, tables, net, uri, monotimes, times]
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
  for ctx in [session.verifyContext, session.noVerifyContext]:
    if ctx != nil: ctx.destroyContext()
  session.verifyContext = nil
  session.noVerifyContext = nil

proc proxyUrl(proxy: string): string =
  if proxy.len == 0: ""
  elif "://" in proxy: proxy
  else: "http://" & proxy

proc sslContext(session: HttpSession, ignoreCertErrors: bool): SslContext =
  ## Built on first use and kept for the session: loading the CA store is costly.
  if ignoreCertErrors:
    if session.noVerifyContext == nil: session.noVerifyContext = newContext(verifyMode = CVerifyNone)
    session.noVerifyContext
  else:
    if session.verifyContext == nil: session.verifyContext = newContext(verifyMode = CVerifyPeer)
    session.verifyContext

proc send(session: HttpSession, verb: HttpMethod, url: string, timeoutMs: int, headers: HttpHeaders,
          body: string, ignoreCertErrors: bool): HttpResponse =
  for key, values in headers.table:
    for value in values:
      if value.find({'\r', '\n', '\0'}) >= 0:
        raise newException(TransportError, "invalid control character in request header")
  let proxy = if session.proxy.len > 0: newProxy(proxyUrl(session.proxy)) else: nil
  let client = newHttpClient(userAgent = session.userAgent, maxRedirects = 0, sslContext = sslContext(session, ignoreCertErrors),
                             timeout = timeoutMs, proxy = proxy, headers = headers)
  defer: client.close()
  # std/httpclient only times single socket operations: the progress callback (called as data arrives)
  # also enforces a total deadline against slow-drip servers and the size cap while the body is read
  let started = getMonoTime()
  let totalMs = if timeoutMs > 0: int64(timeoutMs) * 2 else: 0'i64
  client.onProgressChanged = proc (total, progress, speed: BiggestInt) {.closure, gcsafe.} =
    if progress > MaxResponseBytes: raise newException(TransportError, "response too large")
    if totalMs > 0 and (getMonoTime() - started).inMilliseconds > totalMs:
      raise newException(TransportError, "request took too long")
  try:
    # redirects are followed here (not by std/httpclient) to learn whether the whole chain was permanent
    var target = url
    var verbNow = verb
    var payload = body
    var hops = 0
    var allPermanent = true
    var permanent = ""   # where the leading run of 301/308 hops ended
    var response: Response
    while true:
      response = client.request(target, verbNow, payload)
      let status = response.code.int
      if status notin [301, 302, 303, 307, 308] or not response.headers.hasKey("location"): break
      if hops >= MaxRedirects: raise newException(TransportError, "too many redirects")
      inc hops
      if status notin [301, 308]: allPermanent = false
      let next = $combine(parseUri(target), parseUri($response.headers["location"]))
      if not (next.startsWith("http://") or next.startsWith("https://")):
        raise newException(TransportError, "redirect to an unsupported address")
      target = next
      if allPermanent: permanent = next
      if status == 303 or (status in [301, 302] and verbNow in [HttpPost, HttpPatch]):
        verbNow = HttpGet
        payload = ""
    var table = initTable[string, string]()
    for key, value in response.headers.table:
      table[key.toLowerAscii()] = value[^1]
    let code = response.code.int
    if response.body.len > MaxResponseBytes:
      raise newException(TransportError, "response too large")
    var text = ""
    if code != 304:
      text = decompressBody(response.body, table.getOrDefault("content-encoding", ""))
    HttpResponse(statusCode: code, headers: table, body: text,
                 permanentUrl: if code in [200, 304]: permanent else: "")
  except TransportError as err:
    raise err
  except CatchableError as err:
    raise newException(TransportError, err.msg.splitLines()[0])

proc httpGet*(session: HttpSession, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = ""): HttpResponse =
  ## Raises TransportError ONLY on a transport-level failure. Sends
  ## If-None-Match/If-Modified-Since only for non-empty arguments. The body
  ## comes back decompressed, like the WinHTTP backend.
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br"})
  if etag.len > 0: headers["If-None-Match"] = etag
  if lastModified.len > 0: headers["If-Modified-Since"] = lastModified
  send(session, HttpGet, url, timeoutMs, headers, "", false)

proc httpPostJson*(session: HttpSession, url: string, timeoutMs: int, jsonBody: string,
                   bearerToken: string = "", ignoreCertErrors = false,
                   extraHeaders: openArray[(string, string)] = []): HttpResponse =
  ## POSTs `jsonBody` as application/json (optionally with an Authorization: Bearer header and further headers).
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br", "Content-Type": "application/json"})
  if bearerToken.len > 0: headers["Authorization"] = "Bearer " & bearerToken
  for (name, value) in extraHeaders:
    let key = name.strip
    if key.len > 0: headers[key] = value.strip
  send(session, HttpPost, url, timeoutMs, headers, jsonBody, ignoreCertErrors)

proc httpRequest*(session: HttpSession, verb, url: string, timeoutMs: int, etag: string = "",
                  lastModified: string = "", extraHeaders: seq[string] = @[], reqBody: string = "",
                  ignoreCertErrors = false, manualRedirects = false): HttpResponse =
  ## The general request of the WinHTTP backend (same name and parameters): any verb, "Name: value" header lines, a body.
  ## `manualRedirects` is ignored (redirects are followed here, up to 5).
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br"})
  if etag.len > 0: headers["If-None-Match"] = etag
  if lastModified.len > 0: headers["If-Modified-Since"] = lastModified
  for line in extraHeaders:
    let colon = line.find(':')
    if colon > 0: headers[line[0 ..< colon].strip] = line[colon + 1 .. ^1].strip
  let m = case verb.toUpperAscii
    of "POST": HttpPost
    of "PUT": HttpPut
    of "DELETE": HttpDelete
    of "HEAD": HttpHead
    else: HttpGet
  send(session, m, url, timeoutMs, headers, reqBody, ignoreCertErrors)
