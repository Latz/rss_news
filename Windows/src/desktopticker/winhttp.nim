## Synchronous HTTPS/HTTP GET via Windows' built-in WinHTTP (winhttp.dll).
## No OpenSSL DLLs required; certificate validation uses the Windows store.

import std/[strutils, uri]
import winim/lean

const winhttpDll = "winhttp.dll"

type
  HINTERNET = pointer

const
  WINHTTP_ACCESS_TYPE_DEFAULT_PROXY = DWORD(0)
  WINHTTP_FLAG_SECURE               = DWORD(0x00800000)
  WINHTTP_OPTION_CONNECT_TIMEOUT    = DWORD(3)
  WINHTTP_OPTION_SEND_TIMEOUT       = DWORD(5)
  WINHTTP_OPTION_RECEIVE_TIMEOUT    = DWORD(6)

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

type WinHttpError* = object of CatchableError

proc setTimeoutOpt(h: HINTERNET, opt: DWORD, ms: int32) =
  var v = ms
  discard WinHttpSetOption(h, opt, addr v, DWORD(sizeof(v)))

proc httpGet*(url: string, timeoutMs: int): string =
  ## Fetches `url` and returns the response body as a UTF-8 string.
  ## Raises WinHttpError on network or HTTP-level failure.
  let parsed   = parseUri(url)
  let isHttps  = parsed.scheme.toLowerAscii() == "https"
  let host     = parsed.hostname
  let port     = if parsed.port.len > 0: parsed.port.parseInt().uint16
                 elif isHttps: 443'u16
                 else: 80'u16
  var path     = parsed.path
  if path.len == 0: path = "/"
  if parsed.query.len > 0: path &= "?" & parsed.query

  let wAgent   = newWideCString("DesktopTicker/1.0")
  let hSession = WinHttpOpen(wAgent, WINHTTP_ACCESS_TYPE_DEFAULT_PROXY,
                              WideCString(nil), WideCString(nil), DWORD(0))
  if hSession == nil:
    raise newException(WinHttpError, "WinHttpOpen failed")
  defer: discard WinHttpCloseHandle(hSession)

  let ms = timeoutMs.int32
  setTimeoutOpt(hSession, WINHTTP_OPTION_CONNECT_TIMEOUT, ms)
  setTimeoutOpt(hSession, WINHTTP_OPTION_SEND_TIMEOUT,    ms)
  setTimeoutOpt(hSession, WINHTTP_OPTION_RECEIVE_TIMEOUT, ms)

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

  if WinHttpSendRequest(hRequest, WideCString(nil), DWORD(0),
                         nil, DWORD(0), DWORD(0), DWORD_PTR(0)) == 0:
    raise newException(WinHttpError, "WinHttpSendRequest failed")

  if WinHttpReceiveResponse(hRequest, nil) == 0:
    raise newException(WinHttpError, "WinHttpReceiveResponse failed")

  result = ""
  while true:
    var avail: DWORD = 0
    if WinHttpQueryDataAvailable(hRequest, addr avail) == 0 or avail == 0:
      break
    var buf = newString(avail.int)
    var read: DWORD = 0
    if WinHttpReadData(hRequest, addr buf[0], avail, addr read) != 0 and read > 0:
      result.add(buf.substr(0, read.int - 1))
    else:
      break
