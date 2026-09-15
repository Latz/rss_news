## Synchronous HTTPS/HTTP GET via Windows' built-in WinHTTP (winhttp.dll).
## No OpenSSL DLLs required; certificate validation uses the Windows store.

import std/[strutils, uri, tables]
import winim/lean
import ./compression

const winhttpDll = "winhttp.dll"

type
  HINTERNET* = pointer

const
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = DWORD(0)
  WINHTTP_FLAG_SECURE               = DWORD(0x00800000)
  WINHTTP_OPTION_CONNECT_TIMEOUT    = DWORD(3)
  WINHTTP_OPTION_SEND_TIMEOUT       = DWORD(5)
  WINHTTP_OPTION_RECEIVE_TIMEOUT    = DWORD(6)
  WINHTTP_QUERY_STATUS_CODE         = DWORD(19)
  WINHTTP_QUERY_RAW_HEADERS_CRLF    = DWORD(22)
  WINHTTP_QUERY_FLAG_NUMBER         = DWORD(0x20000000)

## App name/version/contact sent as the User-Agent to every feed host, per
## RSS/HTTP best practice so a host operator can identify and contact the
## client behind unexpected traffic. Placeholder URL -- this repo has no
## public remote configured yet; swap in a real project URL once it does.
const DefaultUserAgent* = "DesktopTicker/0.1 (+https://example.com/desktopticker)"

proc WinHttpOpen(pszAgent: WideCString, dwAccessType: DWORD,
                  pszProxy: WideCString, pszProxyBypass: WideCString,
                  dwFlags: DWORD): HINTERNET
  {.importc: "WinHttpOpen", dynlib: winhttpDll, stdcall.}

proc WinHttpConnect(hSession: HINTERNET, pswzServerName: WideCString,
                     nServerPort: WORD, dwReserved: DWORD): HINTERNET
  {.importc: "WinHttpConnect", dynlib: winhttpDll, stdcall.}

proc WinHttpOpenRequest(hConnect: HINTERNET, pwszVerb: WideCString,
                         pwszObjectName: WideCString, pwszVersion: WideCString,
                         pwszReferrer: WideCString, ppwszAcceptTypes: pointer,
                         dwFlags: DWORD): HINTERNET
  {.importc: "WinHttpOpenRequest", dynlib: winhttpDll, stdcall.}

proc WinHttpSendRequest(hRequest: HINTERNET, pwszHeaders: WideCString,
                         dwHeadersLength: DWORD, lpOptional: pointer,
                         dwOptionalLength: DWORD, dwTotalLength: DWORD,
                         dwContext: DWORD_PTR): WINBOOL
  {.importc: "WinHttpSendRequest", dynlib: winhttpDll, stdcall.}

proc WinHttpReceiveResponse(hRequest: HINTERNET, lpReserved: pointer): WINBOOL
  {.importc: "WinHttpReceiveResponse", dynlib: winhttpDll, stdcall.}

proc WinHttpQueryDataAvailable(hRequest: HINTERNET,
                                lpdwNumberOfBytesAvailable: ptr DWORD): WINBOOL
  {.importc: "WinHttpQueryDataAvailable", dynlib: winhttpDll, stdcall.}

proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer,
                      dwNumberOfBytesToRead: DWORD,
                      lpdwNumberOfBytesRead: ptr DWORD): WINBOOL
  {.importc: "WinHttpReadData", dynlib: winhttpDll, stdcall.}

proc WinHttpCloseHandle(hInternet: HINTERNET): WINBOOL
  {.importc: "WinHttpCloseHandle", dynlib: winhttpDll, stdcall.}

proc WinHttpSetOption(hInternet: HINTERNET, dwOption: DWORD,
                       lpBuffer: pointer, dwBufferLength: DWORD): WINBOOL
  {.importc: "WinHttpSetOption", dynlib: winhttpDll, stdcall.}

proc WinHttpQueryHeaders(hRequest: HINTERNET, dwInfoLevel: DWORD,
                          pwszName: WideCString, lpBuffer: pointer,
                          lpdwBufferLength: ptr DWORD, lpdwIndex: ptr DWORD): WINBOOL
  {.importc: "WinHttpQueryHeaders", dynlib: winhttpDll, stdcall.}

type
  WinHttpError* = object of CatchableError

  HttpResponse* = object
    statusCode*: int
    headers*: Table[string, string] # keys lowercased; last-wins on duplicate
    body*: string                   # raw bytes, already decompressed
                                     # (gzip/deflate/br -- see compression.nim)
                                     # based on Content-Encoding; NOT charset-
                                     # transcoded -- see charset.nim

proc parseRawHeaders*(raw: string): Table[string, string] =
  ## Parses a WINHTTP_QUERY_RAW_HEADERS_CRLF-style blob (CRLF-joined
  ## "Name: value" lines, no trailing status line) into a lowercased-key
  ## table. A pure function so it's unit-testable without a live request.
  result = initTable[string, string]()
  for line in raw.split("\r\n"):
    if line.len == 0:
      continue
    let idx = line.find(": ")
    if idx < 0:
      continue
    let key = line[0 ..< idx].strip().toLowerAscii()
    let val = line[idx + 2 .. ^1].strip()
    if key.len > 0:
      result[key] = val

proc setTimeoutOpt(h: HINTERNET, opt: DWORD, ms: int32) =
  var v = ms
  discard WinHttpSetOption(h, opt, addr v, DWORD(sizeof(v)))

proc openSession*(userAgent: string = DefaultUserAgent): HINTERNET =
  ## A WinHTTP session to reuse across requests: WinHTTP pools keep-alive
  ## connections and TLS sessions per session handle.
  let wAgent   = newWideCString(userAgent)
  let hSession = WinHttpOpen(wAgent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                              WideCString(nil), WideCString(nil), DWORD(0))
  if hSession == nil:
    raise newException(WinHttpError, "WinHttpOpen failed")
  hSession

proc closeSession*(hSession: HINTERNET) =
  discard WinHttpCloseHandle(hSession)

proc queryStatusCode(hRequest: HINTERNET): int =
  var statusCode: DWORD = 0
  var statusSize = DWORD(sizeof(statusCode))
  let ok = WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
                                WideCString(nil), addr statusCode, addr statusSize, nil)
  if ok == 0:
    return 0
  statusCode.int

proc queryRawHeaders(hRequest: HINTERNET): string =
  var size: DWORD = 0
  # First call with a nil buffer just to learn the required size.
  discard WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                               WideCString(nil), nil, addr size, nil)
  if size == 0:
    return ""
  var buf = newWideCString(size.int div 2)
  let ok = WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                                WideCString(nil), addr buf[0], addr size, nil)
  if ok == 0:
    return ""
  $buf

proc httpGet*(hSession: HINTERNET, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = ""): HttpResponse =
  ## Fetches `url` on `hSession` (see openSession) and returns its status
  ## code, response headers, and body.
  ## Raises WinHttpError ONLY on a transport-level failure (DNS/connect/TLS/
  ## timeout/handle-open failure) -- an HTTP-level outcome (200, 304, 404,
  ## 429, 5xx, ...) is a normal return via .statusCode, not an exception.
  ##
  ## Sends If-None-Match/If-Modified-Since only when the caller supplies a
  ## non-empty `etag`/`lastModified` (values previously received from this
  ## same host) -- never synthesizes either locally.
  let parsed   = parseUri(url)
  let isHttps  = parsed.scheme.toLowerAscii() == "https"
  let host     = parsed.hostname
  let port     = if parsed.port.len > 0: parsed.port.parseInt().uint16
                 elif isHttps: 443'u16
                 else: 80'u16
  var path     = parsed.path
  if path.len == 0: path = "/"
  if parsed.query.len > 0: path &= "?" & parsed.query

  let wHost    = newWideCString(host)
  let hConnect = WinHttpConnect(hSession, wHost, port.WORD, DWORD(0))
  if hConnect == nil:
    raise newException(WinHttpError, "WinHttpConnect failed for " & host)
  defer: discard WinHttpCloseHandle(hConnect)

  let wVerb    = newWideCString("GET")
  let wPath    = newWideCString(path)
  let flags    = if isHttps: WINHTTP_FLAG_SECURE else: DWORD(0)
  let hRequest = WinHttpOpenRequest(hConnect, wVerb, wPath,
                                     WideCString(nil), WideCString(nil),
                                     nil, flags)
  if hRequest == nil:
    raise newException(WinHttpError, "WinHttpOpenRequest failed")
  defer: discard WinHttpCloseHandle(hRequest)

  # Per request, since the session is shared by callers with different timeouts.
  let ms = timeoutMs.int32
  setTimeoutOpt(hRequest, WINHTTP_OPTION_CONNECT_TIMEOUT, ms)
  setTimeoutOpt(hRequest, WINHTTP_OPTION_SEND_TIMEOUT,    ms)
  setTimeoutOpt(hRequest, WINHTTP_OPTION_RECEIVE_TIMEOUT, ms)

  # WinHTTP's own built-in decompression (WINHTTP_OPTION_DECOMPRESSION) only
  # understands gzip/deflate, not Brotli, and ties our Accept-Encoding header
  # to whatever it auto-generates. So it's left untouched here entirely:
  # Accept-Encoding is sent explicitly below, the response body comes back
  # exactly as the server sent it, and compression.decompressBody handles
  # all three encodings uniformly (see there).
  var headerLines: seq[string] = @["Accept-Encoding: gzip, deflate, br"]
  if etag.len > 0: headerLines.add("If-None-Match: " & etag)
  if lastModified.len > 0: headerLines.add("If-Modified-Since: " & lastModified)
  let headerBlock = if headerLines.len > 0: headerLines.join("\r\n") & "\r\n" else: ""
  let wHeaders = newWideCString(headerBlock)

  if WinHttpSendRequest(hRequest, wHeaders, DWORD(headerBlock.len),
                         nil, DWORD(0), DWORD(0), DWORD_PTR(0)) == 0:
    raise newException(WinHttpError, "WinHttpSendRequest failed")

  if WinHttpReceiveResponse(hRequest, nil) == 0:
    raise newException(WinHttpError, "WinHttpReceiveResponse failed")

  let statusCode = queryStatusCode(hRequest)
  let headers = parseRawHeaders(queryRawHeaders(hRequest))

  var body = ""
  # A 304 has no body per HTTP semantics -- skip the read loop entirely
  # (avoids blocking on WinHttpQueryDataAvailable for a response that will
  # never deliver bytes on some servers) and abort immediately, per spec.
  if statusCode != 304:
    while true:
      var avail: DWORD = 0
      if WinHttpQueryDataAvailable(hRequest, addr avail) == 0 or avail == 0:
        break
      var buf = newString(avail.int)
      var read: DWORD = 0
      if WinHttpReadData(hRequest, addr buf[0], avail, addr read) != 0 and read > 0:
        body.add(buf.substr(0, read.int - 1))
      else:
        break
    body = decompressBody(body, headers.getOrDefault("content-encoding", ""))

  HttpResponse(statusCode: statusCode, headers: headers, body: body)

proc httpGet*(url: string, timeoutMs: int, etag: string = "",
              lastModified: string = "", userAgent: string = DefaultUserAgent): HttpResponse =
  ## One-off request on its own short-lived session.
  let hSession = openSession(userAgent)
  defer: closeSession(hSession)
  httpGet(hSession, url, timeoutMs, etag, lastModified)
