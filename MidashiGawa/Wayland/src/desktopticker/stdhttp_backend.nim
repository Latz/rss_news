## Synchronous HTTP(S) GET on top of std/httpclient, the non-Windows transport
## backend of feedcore (compile with -d:ssl). feedcore/http imports this module
## by name on non-Windows targets, so the program has to put it on the path
## (desktopticker.nim.cfg). Same surface as feedcore/winhttp so
## feedcore/fetcher is backend-agnostic.

import std/[httpclient, strutils, tables]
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

proc httpGet*(session: HttpSession, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = ""): HttpResponse =
  ## Raises TransportError ONLY on a transport-level failure. Sends
  ## If-None-Match/If-Modified-Since only for non-empty arguments. The body
  ## comes back decompressed, like the WinHTTP backend.
  var headers = newHttpHeaders({"Accept-Encoding": "gzip, deflate, br"})
  if etag.len > 0: headers["If-None-Match"] = etag
  if lastModified.len > 0: headers["If-Modified-Since"] = lastModified
  let proxy = if session.proxy.len > 0: newProxy(proxyUrl(session.proxy)) else: nil
  let client = newHttpClient(userAgent = session.userAgent, maxRedirects = 5,
                             timeout = timeoutMs, proxy = proxy, headers = headers)
  defer: client.close()
  try:
    let response = client.request(url, HttpGet)
    var table = initTable[string, string]()
    for key, value in response.headers.table:
      table[key.toLowerAscii()] = value[^1]
    let code = response.code.int
    if response.body.len > MaxResponseBytes:
      raise newException(TransportError, "response too large")
    var body = ""
    if code != 304:
      body = decompressBody(response.body, table.getOrDefault("content-encoding", ""))
    HttpResponse(statusCode: code, headers: table, body: body)
  except CatchableError as err:
    raise newException(TransportError, err.msg.splitLines()[0])
