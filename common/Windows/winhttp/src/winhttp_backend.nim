## Synchronous HTTPS/HTTP GET via Windows' built-in WinHTTP (winhttp.dll): the
## Windows transport backend of feedcore (feedcore/http imports this module by
## name on Windows, so the program puts it on the path). Also used directly for
## the POST requests of Newsboard's AI calls.
## No OpenSSL DLLs required; certificate validation uses the Windows store.

import std/[strutils, uri, tables]
import winim/lean
import winim/inc/winhttp
import feedcore/[compression, httptypes]

export httptypes

export winhttp

const
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = DWORD(0)
  WINHTTP_FLAG_SECURE               = DWORD(0x00800000)
  WINHTTP_OPTION_CONNECT_TIMEOUT    = DWORD(3)
  WINHTTP_OPTION_SEND_TIMEOUT       = DWORD(5)
  WINHTTP_OPTION_RECEIVE_TIMEOUT    = DWORD(6)
  WINHTTP_OPTION_REDIRECT_POLICY    = DWORD(88)
  WINHTTP_OPTION_REDIRECT_POLICY_NEVER = DWORD(0)
  WINHTTP_OPTION_SECURITY_FLAGS     = DWORD(31)
  MaxRedirectHops                   = 8
  WINHTTP_OPTION_CLIENT_CERT_CONTEXT = DWORD(47)
  ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED = DWORD(12044)
  # SECURITY_FLAG_IGNORE_UNKNOWN_CA | _WRONG_USAGE | _CERT_CN_INVALID | _CERT_DATE_INVALID
  IgnoreCertErrors                  = DWORD(0x100 or 0x200 or 0x1000 or 0x2000)
  WINHTTP_QUERY_STATUS_CODE         = DWORD(19)
  WINHTTP_QUERY_RAW_HEADERS_CRLF    = DWORD(22)
  WINHTTP_QUERY_FLAG_NUMBER         = DWORD(0x20000000)

## App name/version/contact sent as the User-Agent to every feed host, per
## RSS/HTTP best practice so a host operator can identify and contact the
## client behind unexpected traffic. Placeholder URL -- this repo has no
## public remote configured yet; swap in a real project URL once it does.
const DefaultUserAgent* = "feedcore/1.0"

type
  WinHttpError* = TransportError
  HttpSession* = HINTERNET ## what openSession returns (the generic name used by http.nim)

proc parseRawHeaders*(raw: string): Table[string, string] =
  ## Parses a WINHTTP_QUERY_RAW_HEADERS_CRLF-style blob (CRLF-joined
  ## "Name: value" lines, no trailing status line) into a lowercased-key
  ## table. A repeated header is folded into one comma-separated value (RFC 9110 5.3), in order;
  ## a line repeating an identical value is dropped, so a server that sends e.g. Content-Type twice
  ## doesn't turn it into "x, x". A pure function so it's unit-testable without a live request.
  result = initTable[string, string]()
  for line in raw.split("\r\n"):
    if line.len == 0:
      continue
    let idx = line.find(": ")
    if idx < 0:
      continue
    let key = line[0 ..< idx].strip().toLowerAscii()
    let val = line[idx + 2 .. ^1].strip()
    if key.len == 0:
      continue
    if key notin result:
      result[key] = val
    elif val notin result[key].split(", "):
      result[key] = result[key] & ", " & val

const DefaultTimeoutMs* = 30_000 ## used when a caller passes a non-positive timeout

proc effectiveTimeoutMs*(timeoutMs: int): int32 =
  ## WinHTTP treats 0 and negative timeouts as "wait forever", which would hang a feed fetch on a
  ## stalled server: those fall back to DefaultTimeoutMs. Values beyond int32 are clamped.
  if timeoutMs <= 0: DefaultTimeoutMs.int32
  elif timeoutMs > int32.high.int: int32.high
  else: timeoutMs.int32

proc proxyForWinHttp*(proxy: string): string =
  ## WinHTTP wants "host:port" (or "http=host:port;https=..."), not a URL:
  ## drops a leading "http://"/"https://" and any trailing "/".
  result = proxy.strip()
  for scheme in ["http://", "https://"]:
    if result.toLowerAscii().startsWith(scheme):
      result = result[scheme.len .. ^1]
  result = result.strip(chars = {'/'})

const WinHttpAccessTypeAutomaticProxy = DWORD(4) ## WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY (Windows 8.1+), not in winim

proc openSession*(userAgent: string = DefaultUserAgent, proxy: string = ""): HINTERNET =
  ## A WinHTTP session to reuse across requests: WinHTTP pools keep-alive
  ## connections and TLS sessions per session handle. `proxy` "" follows the Windows proxy
  ## configuration (system/user proxy settings, WPAD and PAC auto-detection; the machine-wide
  ## WinHTTP proxy on systems older than 8.1), otherwise the named proxy.
  let wAgent   = newWideCString(if userAgent.len > 0: userAgent else: DefaultUserAgent)
  let proxyHostPort = proxyForWinHttp(proxy)
  let hSession =
    if proxyHostPort.len == 0:
      # The plain default mode reads only the machine-wide `netsh winhttp` proxy and would go
      # direct on networks that rely on a PAC file or the user's proxy settings.
      let automatic = WinHttpOpen(wAgent, WinHttpAccessTypeAutomaticProxy,
                                  LPCWSTR(nil), LPCWSTR(nil), DWORD(0))
      if automatic != nil: automatic
      else: # automatic mode unsupported (before Windows 8.1)
        WinHttpOpen(wAgent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                    LPCWSTR(nil), LPCWSTR(nil), DWORD(0))
    else:
      let wProxy = newWideCString(proxyHostPort)
      WinHttpOpen(wAgent, WINHTTP_ACCESS_TYPE_NAMED_PROXY,
                  wProxy, LPCWSTR(nil), DWORD(0))
  if hSession == nil:
    raise newException(WinHttpError, "WinHttpOpen failed")
  hSession

proc closeSession*(hSession: HINTERNET) =
  discard WinHttpCloseHandle(hSession)

proc queryStatusCode(hRequest: HINTERNET): int =
  var statusCode: DWORD = 0
  var statusSize = DWORD(sizeof(statusCode))
  let success = WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
                                     LPCWSTR(nil), addr statusCode, addr statusSize, nil)
  if success == 0:
    return 0
  statusCode.int

proc queryRawHeaders(hRequest: HINTERNET): string =
  var size: DWORD = 0
  # First call with a nil buffer just to learn the required size.
  discard WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                               LPCWSTR(nil), nil, addr size, nil)
  if size == 0:
    return ""
  var wideBuf = newWideCString(size.int div 2)
  let success = WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                                     LPCWSTR(nil), addr wideBuf[0], addr size, nil)
  if success == 0:
    return ""
  $wideBuf

proc buildHeaderBlock*(extraHeaders: seq[string], etag = "", lastModified = ""): string =
  ## The CRLF-terminated request header block. Raises WinHttpError if any header contains CR, LF or NUL,
  ## which would split the request or inject headers (etag/lastModified come from server responses,
  ## extraHeaders may carry a caller-supplied token).
  var lines: seq[string] = @["Accept-Encoding: gzip, deflate, br"]
  lines.add(extraHeaders)
  if etag.len > 0: lines.add("If-None-Match: " & etag)
  if lastModified.len > 0: lines.add("If-Modified-Since: " & lastModified)
  for line in lines:
    if line.find({'\r', '\n', '\0'}) >= 0:
      raise newException(WinHttpError, "invalid control character in request header")
  lines.join("\r\n") & "\r\n"

proc httpRequest*(hSession: HINTERNET, verb, url: string, timeoutMs: int, etag: string = "",
                  lastModified: string = "", extraHeaders: seq[string] = @[],
                  reqBody: string = "", ignoreCertErrors = false,
                  manualRedirects = false): HttpResponse =
  ## `ignoreCertErrors` accepts an untrusted, expired or mismatching TLS certificate (self-signed servers on a LAN).
  ## Fetches `url` on `hSession` (see openSession) and returns its status
  ## code, response headers, and body.
  ## Raises WinHttpError ONLY on a transport-level failure (DNS/connect/TLS/
  ## timeout/handle-open failure) -- an HTTP-level outcome (200, 304, 404,
  ## 429, 5xx, ...) is a normal return via .statusCode, not an exception.
  ##
  ## `manualRedirects` turns WinHTTP's own redirect following off, so the caller sees each 3xx (httpGet).
  ## Sends If-None-Match/If-Modified-Since only when the caller supplies a
  ## non-empty `etag`/`lastModified` (values previously received from this
  ## same host) -- never synthesizes either locally.
  let parsed   = parseUri(url)
  let scheme   = parsed.scheme.toLowerAscii()
  if scheme notin ["http", "https"]:
    raise newException(WinHttpError, "unsupported URL scheme in '" & url & "'")
  let isHttps  = scheme == "https"
  let host     = parsed.hostname
  if host.len == 0:
    raise newException(WinHttpError, "missing host in URL '" & url & "'")
  var portNum  = if isHttps: 443 else: 80
  if parsed.port.len > 0:
    try: portNum = parseInt(parsed.port)
    except ValueError: portNum = -1
    if portNum < 1 or portNum > 65535:
      raise newException(WinHttpError, "invalid port '" & parsed.port & "' in URL '" & url & "'")
  let port     = portNum.uint16
  var path     = parsed.path
  if path.len == 0: path = "/"
  if parsed.query.len > 0: path &= "?" & parsed.query

  let wHost    = newWideCString(host)
  let hConnect = WinHttpConnect(hSession, wHost, port.WORD, DWORD(0))
  if hConnect == nil:
    raise newException(WinHttpError, "WinHttpConnect failed for " & host)
  defer: discard WinHttpCloseHandle(hConnect)

  let wVerb    = newWideCString(verb)
  let wPath    = newWideCString(path)
  let flags    = if isHttps: WINHTTP_FLAG_SECURE else: DWORD(0)
  let hRequest = WinHttpOpenRequest(hConnect, wVerb, wPath,
                                     LPCWSTR(nil), LPCWSTR(nil),
                                     nil, flags)
  if hRequest == nil:
    raise newException(WinHttpError, "WinHttpOpenRequest failed")
  defer: discard WinHttpCloseHandle(hRequest)

  # Per request, since the session is shared by callers with different timeouts.
  let timeoutMillis = effectiveTimeoutMs(timeoutMs)
  # resolve, connect, send, receive
  if WinHttpSetTimeouts(hRequest, timeoutMillis, timeoutMillis, timeoutMillis, timeoutMillis) == 0:
    raise newException(WinHttpError, "WinHttpSetTimeouts failed (error " & $GetLastError() & ")")
  if manualRedirects:
    # Must not fail silently: httpGet relies on seeing each 3xx to detect permanent redirects.
    var policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER
    if WinHttpSetOption(hRequest, WINHTTP_OPTION_REDIRECT_POLICY, addr policy, DWORD(sizeof(policy))) == 0:
      raise newException(WinHttpError, "setting the redirect policy failed (error " & $GetLastError() & ")")
  if ignoreCertErrors and isHttps:
    var secFlags = IgnoreCertErrors
    if WinHttpSetOption(hRequest, WINHTTP_OPTION_SECURITY_FLAGS, addr secFlags, DWORD(sizeof(secFlags))) == 0:
      raise newException(WinHttpError, "ignoring certificate errors failed (error " & $GetLastError() & ")")

  # WinHTTP's own built-in decompression (WINHTTP_OPTION_DECOMPRESSION) only
  # understands gzip/deflate, not Brotli, and ties our Accept-Encoding header
  # to whatever it auto-generates. So it's left untouched here entirely:
  # Accept-Encoding is sent explicitly below, the response body comes back
  # exactly as the server sent it, and compression.decompressBody handles
  # all three encodings uniformly (see there).
  let headerBlock = buildHeaderBlock(extraHeaders, etag, lastModified)
  let wHeaders = newWideCString(headerBlock)

  let bodyPtr: pointer = if reqBody.len > 0: unsafeAddr reqBody[0] else: nil
  let bodyLen = DWORD(reqBody.len)
  proc send(): bool =
    # Length -1: wHeaders is null-terminated UTF-16 (headerBlock.len counts UTF-8 bytes, not wide chars).
    WinHttpSendRequest(hRequest, wHeaders, DWORD(-1),
                       bodyPtr, bodyLen, bodyLen, DWORD_PTR(0)) != 0
  var sent = send()
  if not sent and GetLastError() == ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:
    # The server asks for a client certificate (optional for most servers, e.g. a self-signed feeddaemon):
    # carry on without one instead of failing
    discard WinHttpSetOption(hRequest, WINHTTP_OPTION_CLIENT_CERT_CONTEXT, nil, DWORD(0))
    sent = send()
  if not sent:
    raise newException(WinHttpError, "WinHttpSendRequest failed (error " & $GetLastError() & ")")

  if WinHttpReceiveResponse(hRequest, nil) == 0:
    raise newException(WinHttpError, "WinHttpReceiveResponse failed (error " & $GetLastError() & ")")

  let statusCode = queryStatusCode(hRequest)
  let headers = parseRawHeaders(queryRawHeaders(hRequest))

  var body = ""
  # A 304 has no body per HTTP semantics -- skip the read loop entirely
  # (avoids blocking on WinHttpQueryDataAvailable for a response that will
  # never deliver bytes on some servers) and abort immediately, per spec.
  if statusCode != 304:
    # A feed is small: refuse a response that announces, or turns out to be, far more than that
    # instead of buffering it until the timeout.
    var declared = -1
    try: declared = parseInt(headers.getOrDefault("content-length", "-1").strip())
    except ValueError: discard
    if declared > MaxResponseBytes:
      raise newException(WinHttpError, "response too large (" & $declared & " bytes)")
    while true:
      var avail: DWORD = 0
      if WinHttpQueryDataAvailable(hRequest, addr avail) == 0:
        raise newException(WinHttpError, "WinHttpQueryDataAvailable failed (error " & $GetLastError() & ")")
      if avail == 0:
        break
      var chunk = newString(avail.int)
      var read: DWORD = 0
      if WinHttpReadData(hRequest, addr chunk[0], avail, addr read) == 0:
        raise newException(WinHttpError, "WinHttpReadData failed (error " & $GetLastError() & ")")
      if read == 0:
        break
      chunk.setLen(read.int)
      body.add(chunk)
      if body.len > MaxResponseBytes:
        raise newException(WinHttpError, "response too large (over " & $MaxResponseBytes & " bytes)")
    # Content-Length counts the bytes on the wire (before decompression), like `body` here.
    if declared >= 0 and body.len < declared:
      raise newException(WinHttpError, "truncated response (" & $body.len & " of " & $declared & " bytes)")
    body = decompressBody(body, headers.getOrDefault("content-encoding", ""))

  HttpResponse(statusCode: statusCode, headers: headers, body: body)

proc httpGet*(hSession: HINTERNET, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = ""): HttpResponse =
  ## Follows redirects itself (up to MaxRedirectHops) to learn which ones are permanent: when the
  ## chain starts with 301/308 hops (never https -> http), the response's `permanentUrl` is the target
  ## of the last of them. A 3xx without a usable Location, or past the hop limit, is returned as is.
  var current = url
  var permanent = ""
  var stillPermanent = true
  for hop in 0 .. MaxRedirectHops:
    result = httpRequest(hSession, "GET", current, timeoutMs, etag, lastModified, manualRedirects = true)
    if result.statusCode notin [301, 302, 303, 307, 308]: break
    let location = result.headers.getOrDefault("location", "").strip()
    if location.len == 0 or hop == MaxRedirectHops: break
    var next = ""
    try: next = $combine(parseUri(current), parseUri(location))
    except CatchableError: break
    if not next.toLowerAscii().startsWith("http"): break
    let downgrade = current.toLowerAscii().startsWith("https") and not next.toLowerAscii().startsWith("https")
    if stillPermanent and result.statusCode in [301, 308] and not downgrade: permanent = next
    else: stillPermanent = false
    current = next
  if result.statusCode in [200, 304]: result.permanentUrl = permanent

proc httpPostJson*(hSession: HINTERNET, url: string, timeoutMs: int, jsonBody: string,
                   bearerToken: string = "", ignoreCertErrors = false): HttpResponse =
  ## POSTs `jsonBody` as application/json (optionally with an Authorization: Bearer header).
  var headers = @["Content-Type: application/json"]
  if bearerToken.len > 0: headers.add("Authorization: Bearer " & bearerToken)
  httpRequest(hSession, "POST", url, timeoutMs, "", "", headers, jsonBody, ignoreCertErrors)
