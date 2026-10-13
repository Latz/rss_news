## Synchronous HTTP(S) GET/POST on top of std/httpclient, the Linux transport
## backend of feedcore (compile with -d:ssl). feedcore/http imports this module
## by name on non-Windows targets, so the program puts it on the path (nim.cfg).
## Same surface as common/Windows/winhttp (httpGet, httpPostJson) so feedcore/fetcher
## and the shared newsboard code are backend-agnostic.

import std/[httpclient, strutils, tables, net]
import feedcore/[compression, httptypes]

export httptypes

const DefaultUserAgent* = "feedcore/1.0"

type
  HttpSession* = ref object
    userAgent: string
    proxy: string

proc openSession*(userAgent: string = DefaultUserAgent, proxy: string = ""): HttpSession =
  ## std/httpclient has no reusable session handle; this just carries the
  ## settings. `proxy` "" = no proxy, else "host:port" or a full URL.
  HttpSession(userAgent: if userAgent.len > 0: userAgent else: DefaultUserAgent,
              proxy: proxy.strip())

proc closeSession*(session: HttpSession) = discard

proc proxyUrl(proxy: string): string =
  if proxy.len == 0: ""
  elif "://" in proxy: proxy
  else: "http://" & proxy

proc send(session: HttpSession, verb: HttpMethod, url: string, timeoutMs: int, headers: HttpHeaders,
          body: string, ignoreCertErrors: bool): HttpResponse =
  for key, values in headers.table:
    for value in values:
      if value.find({'\r', '\n', '\0'}) >= 0:
        raise newException(TransportError, "invalid control character in request header")
  let proxy = if session.proxy.len > 0: newProxy(proxyUrl(session.proxy)) else: nil
  let context = newContext(verifyMode = if ignoreCertErrors: CVerifyNone else: CVerifyPeer)
  let client = newHttpClient(userAgent = session.userAgent, maxRedirects = 5, sslContext = context,
                             timeout = timeoutMs, proxy = proxy, headers = headers)
  defer: client.close()
  try:
    let response = client.request(url, verb, body)
    var table = initTable[string, string]()
    for key, value in response.headers.table:
      table[key.toLowerAscii()] = value[^1]
    let code = response.code.int
    if response.body.len > MaxResponseBytes:
      raise newException(TransportError, "response too large")
    var text = ""
    if code != 304:
      text = decompressBody(response.body, table.getOrDefault("content-encoding", ""))
    HttpResponse(statusCode: code, headers: table, body: text)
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
  ## `manualRedirects` is ignored (std/httpclient follows up to 5 redirects).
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
