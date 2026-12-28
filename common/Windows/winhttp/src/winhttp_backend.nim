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
  MaxRedirectHops = 8
  # Accept an unknown CA, wrong usage, a mismatching name and an expired certificate.
  IgnoreCertErrors = DWORD(SECURITY_FLAG_IGNORE_UNKNOWN_CA or SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE or
                           SECURITY_FLAG_IGNORE_CERT_CN_INVALID or SECURITY_FLAG_IGNORE_CERT_DATE_INVALID)

## App name/version/contact sent as the User-Agent to every feed host, per
## RSS/HTTP best practice so a host operator can identify and contact the
## client behind unexpected traffic. Placeholder URL -- this repo has no
## public remote configured yet; swap in a real project URL once it does.
const DefaultUserAgent* = "feedcore/1.0"

type
  WinHttpError* = TransportError
  HttpSession* = HINTERNET ## what openSession returns (the generic name used by http.nim)

proc winHttpErrorText*(code: int): string =
  ## A readable reason for the common WinHTTP failures; the number stays in the text (callers look for "12175" / "12029").
  let reason = case code
    of 12002: "the server did not answer in time"
    of 12005, 12006: "not a valid web address"
    of 12007: "the server name was not found"
    of 12029: "could not connect to the server"
    of 12030, 12031: "the server closed the connection"
    of 12152: "the server sent an invalid reply"
    of 12156: "the redirect failed"
    of 12157: "the secure connection (TLS) could not be set up"
    of 12175, 12037, 12038, 12045: "the server's security certificate was not accepted (invalid, expired or for another name)"
    else: "the request failed"
  reason & " (WinHTTP error " & $code & ")"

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
    let separatorPos = line.find(": ")
    if separatorPos < 0:
      continue
    let headerName = line[0 ..< separatorPos].strip().toLowerAscii()
    let headerValue = line[separatorPos + 2 .. ^1].strip()
    if headerName.len == 0:
      continue
    if headerName notin result:
      result[headerName] = headerValue
    elif headerValue notin result[headerName].split(", "):
      result[headerName] = result[headerName] & ", " & headerValue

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
  let wideUserAgent   = newWideCString(if userAgent.len > 0: userAgent else: DefaultUserAgent)
  let proxyHostPort = proxyForWinHttp(proxy)
  let httpSession =
    if proxyHostPort.len == 0:
      # The plain default mode reads only the machine-wide `netsh winhttp` proxy and would go
      # direct on networks that rely on a PAC file or the user's proxy settings.
      let automaticSession = WinHttpOpen(wideUserAgent, WinHttpAccessTypeAutomaticProxy,
                                  LPCWSTR(nil), LPCWSTR(nil), DWORD(0))
      if automaticSession != nil: automaticSession
      else: # automatic mode unsupported (before Windows 8.1)
        WinHttpOpen(wideUserAgent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                    LPCWSTR(nil), LPCWSTR(nil), DWORD(0))
    else:
      let wideProxy = newWideCString(proxyHostPort)
      WinHttpOpen(wideUserAgent, WINHTTP_ACCESS_TYPE_NAMED_PROXY,
                  wideProxy, LPCWSTR(nil), DWORD(0))
  if httpSession == nil:
    raise newException(WinHttpError, "WinHttpOpen failed")
  httpSession

proc closeSession*(httpSession: HINTERNET) =
  discard WinHttpCloseHandle(httpSession)

proc queryStatusCode(requestHandle: HINTERNET): int =
  var statusCode: DWORD = 0
  var statusSize = DWORD(sizeof(statusCode))
  let success = WinHttpQueryHeaders(requestHandle, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
                                     LPCWSTR(nil), addr statusCode, addr statusSize, nil)
  if success == 0:
    return 0
  statusCode.int

proc queryRawHeaders(requestHandle: HINTERNET): string =
  var requiredSize: DWORD = 0
  # First call with a nil buffer just to learn the required size.
  discard WinHttpQueryHeaders(requestHandle, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                               LPCWSTR(nil), nil, addr requiredSize, nil)
  if requiredSize == 0:
    return ""
  var wideHeaderBuffer = newWideCString(requiredSize.int div 2)
  let success = WinHttpQueryHeaders(requestHandle, WINHTTP_QUERY_RAW_HEADERS_CRLF,
                                     LPCWSTR(nil), addr wideHeaderBuffer[0], addr requiredSize, nil)
  if success == 0:
    return ""
  $wideHeaderBuffer

proc buildHeaderBlock*(extraHeaders: seq[string], etag = "", lastModified = "", compressed = true): string =
  ## The CRLF-terminated request header block. Raises WinHttpError if any header contains CR, LF or NUL,
  ## which would split the request or inject headers (etag/lastModified come from server responses,
  ## extraHeaders may carry a caller-supplied token). `compressed` = false asks for the plain body (a body read only
  ## in part could not be decompressed).
  var lines: seq[string] = @[if compressed: "Accept-Encoding: gzip, deflate, br" else: "Accept-Encoding: identity"]
  lines.add(extraHeaders)
  if etag.len > 0: lines.add("If-None-Match: " & etag)
  if lastModified.len > 0: lines.add("If-Modified-Since: " & lastModified)
  for line in lines:
    if line.find({'\r', '\n', '\0'}) >= 0:
      raise newException(WinHttpError, "invalid control character in request header")
  lines.join("\r\n") & "\r\n"

type RequestTarget = object
  isHttps: bool
  host, path: string        ## `path` with the query
  port: uint16

proc requestTarget(url: string): RequestTarget =
  ## Raises WinHttpError if `url` is no http(s) address with a host and a valid port.
  let parsedUrl = parseUri(url)
  let scheme = parsedUrl.scheme.toLowerAscii()
  if scheme notin ["http", "https"]:
    raise newException(WinHttpError, "unsupported URL scheme in '" & url & "'")
  result.isHttps = scheme == "https"
  result.host = parsedUrl.hostname
  if result.host.len == 0:
    raise newException(WinHttpError, "missing host in URL '" & url & "'")
  var portNumber = if result.isHttps: 443 else: 80
  if parsedUrl.port.len > 0:
    try: portNumber = parseInt(parsedUrl.port)
    except ValueError: portNumber = -1
    if portNumber < 1 or portNumber > 65535:
      raise newException(WinHttpError, "invalid port '" & parsedUrl.port & "' in URL '" & url & "'")
  result.port = portNumber.uint16
  result.path = parsedUrl.path
  if result.path.len == 0: result.path = "/"
  if parsedUrl.query.len > 0: result.path &= "?" & parsedUrl.query

proc configureRequest(requestHandle: HINTERNET, timeoutMs: int, manualRedirects, ignoreCertErrors: bool) =
  # Per request, since the session is shared by callers with different timeouts.
  let timeoutMillis = effectiveTimeoutMs(timeoutMs)
  # resolve, connect, send, receive
  if WinHttpSetTimeouts(requestHandle, timeoutMillis, timeoutMillis, timeoutMillis, timeoutMillis) == 0:
    raise newException(WinHttpError, "WinHttpSetTimeouts failed (error " & $GetLastError() & ")")
  if manualRedirects:
    # Must not fail silently: httpGet relies on seeing each 3xx to detect permanent redirects.
    var redirectPolicy = DWORD(WINHTTP_OPTION_REDIRECT_POLICY_NEVER) # a DWORD: the option checks the size
    if WinHttpSetOption(requestHandle, WINHTTP_OPTION_REDIRECT_POLICY, addr redirectPolicy, DWORD(sizeof(redirectPolicy))) == 0:
      raise newException(WinHttpError, "setting the redirect policy failed (error " & $GetLastError() & ")")
  if ignoreCertErrors:
    var securityFlags = IgnoreCertErrors
    if WinHttpSetOption(requestHandle, WINHTTP_OPTION_SECURITY_FLAGS, addr securityFlags, DWORD(sizeof(securityFlags))) == 0:
      raise newException(WinHttpError, "ignoring certificate errors failed (error " & $GetLastError() & ")")

proc sendAndReceive(requestHandle: HINTERNET, headerBlock, reqBody: string) =
  ## Sends the request and waits for the response headers.
  let wideHeaders = newWideCString(headerBlock)
  let bodyPtr: pointer = if reqBody.len > 0: unsafeAddr reqBody[0] else: nil
  let bodyLen = DWORD(reqBody.len)
  proc sendRequest(): bool =
    # Length -1: wideHeaders is null-terminated UTF-16 (headerBlock.len counts UTF-8 bytes, not wide chars).
    WinHttpSendRequest(requestHandle, wideHeaders, DWORD(-1),
                       bodyPtr, bodyLen, bodyLen, DWORD_PTR(0)) != 0
  var requestSent = sendRequest()
  if not requestSent and GetLastError() == ERROR_WINHTTP_CLIENT_AUTH_CERT_NEEDED:
    # The server asks for a client certificate (optional for most servers, e.g. a self-signed feeddaemon):
    # carry on without one instead of failing
    discard WinHttpSetOption(requestHandle, WINHTTP_OPTION_CLIENT_CERT_CONTEXT, nil, DWORD(0))
    requestSent = sendRequest()
  if not requestSent:
    raise newException(WinHttpError, winHttpErrorText(int(GetLastError())))

  if WinHttpReceiveResponse(requestHandle, nil) == 0:
    raise newException(WinHttpError, winHttpErrorText(int(GetLastError())))

proc readChunk(requestHandle: HINTERNET): string =
  ## The next bytes of the body, "" at its end.
  var bytesAvailable: DWORD = 0
  if WinHttpQueryDataAvailable(requestHandle, addr bytesAvailable) == 0:
    raise newException(WinHttpError, "WinHttpQueryDataAvailable failed (error " & $GetLastError() & ")")
  if bytesAvailable == 0: return ""
  result = newString(bytesAvailable.int)
  var bytesRead: DWORD = 0
  if WinHttpReadData(requestHandle, addr result[0], bytesAvailable, addr bytesRead) == 0:
    raise newException(WinHttpError, "WinHttpReadData failed (error " & $GetLastError() & ")")
  result.setLen(bytesRead.int)

proc readBody(requestHandle: HINTERNET, declaredLength, maxBodyBytes: int): string =
  ## The body as sent; `declaredLength`: its Content-Length, -1 = unknown. `maxBodyBytes`: see httpRequest.
  # A feed is small: refuse a response that announces, or turns out to be, far more than that
  # instead of buffering it until the timeout.
  if maxBodyBytes <= 0 and declaredLength > MaxResponseBytes:
    raise newException(WinHttpError, "response too large (" & $declaredLength & " bytes)")
  while true:
    let chunk = readChunk(requestHandle)
    if chunk.len == 0: break
    result.add(chunk)
    if maxBodyBytes > 0 and result.len >= maxBodyBytes: break   # enough: the rest is not wanted
    if result.len > MaxResponseBytes:
      raise newException(WinHttpError, "response too large (over " & $MaxResponseBytes & " bytes)")
  # Content-Length counts the bytes on the wire (before decompression), like `result` here.
  if maxBodyBytes <= 0 and declaredLength >= 0 and result.len < declaredLength:
    raise newException(WinHttpError, "truncated response (" & $result.len & " of " & $declaredLength & " bytes)")

# nimqc:ignore(param-count) reason="shared HTTP API, callers name the optional parameters"
proc httpRequest*(httpSession: HINTERNET, verb, url: string, timeoutMs: int, etag: string = "",
                  lastModified: string = "", extraHeaders: seq[string] = @[],
                  reqBody: string = "", ignoreCertErrors = false,
                  manualRedirects = false, maxBodyBytes = 0): HttpResponse =
  ## `maxBodyBytes` > 0: reads at most about that many bytes of the body and stops (the start of a page, e.g. its
  ## <head>), asking for it uncompressed; the body is then not checked against Content-Length.
  ## `ignoreCertErrors` accepts an untrusted, expired or mismatching TLS certificate (self-signed servers on a LAN).
  ## Fetches `url` on `httpSession` (see openSession) and returns its status
  ## code, response headers, and body.
  ## Raises WinHttpError ONLY on a transport-level failure (DNS/connect/TLS/
  ## timeout/handle-open failure) -- an HTTP-level outcome (200, 304, 404,
  ## 429, 5xx, ...) is a normal return via .statusCode, not an exception.
  ##
  ## `manualRedirects` turns WinHTTP's own redirect following off, so the caller sees each 3xx (httpGet).
  ## Sends If-None-Match/If-Modified-Since only when the caller supplies a
  ## non-empty `etag`/`lastModified` (values previously received from this
  ## same host) -- never synthesizes either locally.
  let target = requestTarget(url)
  let wideHost    = newWideCString(target.host)
  let connectionHandle = WinHttpConnect(httpSession, wideHost, target.port.WORD, DWORD(0))
  if connectionHandle == nil:
    raise newException(WinHttpError, "WinHttpConnect failed for " & target.host)
  defer: discard WinHttpCloseHandle(connectionHandle)

  let wideVerb    = newWideCString(verb)
  let widePath    = newWideCString(target.path)
  let openRequestFlags    = if target.isHttps: DWORD(WINHTTP_FLAG_SECURE) else: DWORD(0)
  let requestHandle = WinHttpOpenRequest(connectionHandle, wideVerb, widePath,
                                     LPCWSTR(nil), LPCWSTR(nil),
                                     nil, openRequestFlags)
  if requestHandle == nil:
    raise newException(WinHttpError, "WinHttpOpenRequest failed")
  defer: discard WinHttpCloseHandle(requestHandle)

  configureRequest(requestHandle, timeoutMs, manualRedirects, ignoreCertErrors and target.isHttps)

  # WinHTTP's own built-in decompression (WINHTTP_OPTION_DECOMPRESSION) only
  # understands gzip/deflate, not Brotli, and ties our Accept-Encoding header
  # to whatever it auto-generates. So it's left untouched here entirely:
  # Accept-Encoding is sent explicitly below, the response body comes back
  # exactly as the server sent it, and compression.decompressBody handles
  # all three encodings uniformly (see there).
  sendAndReceive(requestHandle, buildHeaderBlock(extraHeaders, etag, lastModified, compressed = maxBodyBytes <= 0), reqBody)

  let statusCode = queryStatusCode(requestHandle)
  let headers = parseRawHeaders(queryRawHeaders(requestHandle))

  var body = ""
  # A 304 has no body per HTTP semantics -- skip the read loop entirely
  # (avoids blocking on WinHttpQueryDataAvailable for a response that will
  # never deliver bytes on some servers) and abort immediately, per spec.
  if statusCode != 304:
    var declaredLength = -1
    try: declaredLength = parseInt(headers.getOrDefault("content-length", "-1").strip())
    except ValueError: discard
    body = decompressBody(readBody(requestHandle, declaredLength, maxBodyBytes), headers.getOrDefault("content-encoding", ""))

  HttpResponse(statusCode: statusCode, headers: headers, body: body)

proc isHttpsDowngrade*(fromUrl, toUrl: string): bool =
  fromUrl.toLowerAscii().startsWith("https") and not toUrl.toLowerAscii().startsWith("https")

proc redirectTarget(response: HttpResponse, currentUrl: string): string =
  ## Where a 3xx leads, "" when it is not followed.
  let location = response.headers.getOrDefault("location", "").strip()
  if location.len > 0:
    try: result = $combine(parseUri(currentUrl), parseUri(location))
    except CatchableError: discard
  # the 3xx is returned as is: never carry an https request on in clear text
  if not result.toLowerAscii().startsWith("http") or isHttpsDowngrade(currentUrl, result): result = ""

proc httpGet*(httpSession: HINTERNET, url: string, timeoutMs: int, etag: string = "",
              lastModified: string = "", maxBodyBytes = 0): HttpResponse =
  ## Follows redirects itself (up to MaxRedirectHops) to learn which ones are permanent: when the
  ## chain starts with 301/308 hops (never https -> http), the response's `permanentUrl` is the target
  ## of the last of them. A 3xx without a usable Location, or past the hop limit, is returned as is.
  var currentUrl = url
  var permanentRedirectUrl = ""
  var chainStillPermanent = true
  for hopIndex in 0 .. MaxRedirectHops:
    result = httpRequest(httpSession, "GET", currentUrl, timeoutMs, etag, lastModified, manualRedirects = true,
                         maxBodyBytes = maxBodyBytes)
    if result.statusCode notin [301, 302, 303, 307, 308]: break
    if hopIndex == MaxRedirectHops: break
    let nextUrl = redirectTarget(result, currentUrl)
    if nextUrl.len == 0: break
    if chainStillPermanent and result.statusCode in [301, 308]: permanentRedirectUrl = nextUrl
    else: chainStillPermanent = false
    currentUrl = nextUrl
  if result.statusCode in [200, 304]: result.permanentUrl = permanentRedirectUrl

proc httpPostJson*(httpSession: HINTERNET, url: string, timeoutMs: int, jsonBody: string,
                   bearerToken: string = "", ignoreCertErrors = false): HttpResponse =
  ## POSTs `jsonBody` as application/json (optionally with an Authorization: Bearer header).
  var headers = @["Content-Type: application/json"]
  if bearerToken.len > 0: headers.add("Authorization: Bearer " & bearerToken)
  httpRequest(httpSession, "POST", url, timeoutMs, "", "", headers, jsonBody, ignoreCertErrors)
