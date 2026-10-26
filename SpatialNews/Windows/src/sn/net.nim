## WinHTTP client (system TLS, automatic gzip/deflate). No external deps.
import std/strutils
import com

type
  HttpResp* = object
    ok*: bool
    status*: int
    body*: string
    err*: string

proc WinHttpOpen(agent: pointer, access: uint32, proxy, bypass: pointer, flags: uint32): pointer
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpConnect(sess: pointer, server: pointer, port: uint16, reserved: uint32): pointer
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpOpenRequest(conn: pointer, verb, obj, version, referrer, accept: pointer,
                        flags: uint32): pointer
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSendRequest(req: pointer, headers: pointer, hlen: uint32, opt: pointer,
                        optLen, total: uint32, ctx: uint): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReceiveResponse(req: pointer, reserved: pointer): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpQueryHeaders(req: pointer, level: uint32, name, buf: pointer, blen: ptr uint32,
                         idx: ptr uint32): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(req: pointer, buf: pointer, toRead: uint32, read: ptr uint32): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpCloseHandle(h: pointer): int32 {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetTimeouts(h: pointer, resolve, connect, send, recv: int32): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetOption(h: pointer, opt: uint32, buf: pointer, len: uint32): int32
  {.stdcall, dynlib: "winhttp.dll", importc.}

const UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) SpatialNews/0.1"

type UrlParts* = object
  https*: bool
  host*: string
  port*: int
  path*: string

proc splitUrl*(url: string): UrlParts =
  var address = url.strip
  let h = address.find('#')
  if h >= 0: address = address[0 ..< h]
  if address.startsWith("https://"):
    result.https = true
    address = address[8 .. ^1]
  elif address.startsWith("http://"):
    address = address[7 .. ^1]
  else:
    return
  var urlEnd = address.len
  for i, character in address:
    if character in {'/', '?'}:
      urlEnd = i
      break
  var hostPort = address[0 ..< urlEnd]
  var rest = address[urlEnd .. ^1]
  if rest.len == 0 or rest[0] == '?': rest = "/" & rest
  result.path = rest
  result.port = if result.https: 443 else: 80
  let character = hostPort.rfind(':')
  if character > 0:
    try:
      result.port = parseInt(hostPort[character + 1 .. ^1])
      hostPort = hostPort[0 ..< character]
    except ValueError: discard
  result.host = hostPort

proc domainOf*(url: string): string =
  result = splitUrl(url).host.toLowerAscii
  if result.startsWith("www."): result = result[4 .. ^1]

proc resolveUrl*(base, rel: string): string =
  let relative = rel.strip
  if relative.len == 0: return ""
  if relative.startsWith("http://") or relative.startsWith("https://"): return relative
  let baseParts = splitUrl(base)
  if baseParts.host.len == 0: return ""
  let scheme = if baseParts.https: "https://" else: "http://"
  if relative.startsWith("//"): return (if baseParts.https: "https:" else: "http:") & relative
  let origin = scheme & baseParts.host &
    (if (baseParts.https and baseParts.port != 443) or (not baseParts.https and baseParts.port != 80): ":" & $baseParts.port else: "")
  if relative.startsWith("/"): return origin & relative
  var dir = baseParts.path
  let queryStart = dir.find('?')
  if queryStart >= 0: dir = dir[0 ..< queryStart]
  let slash = dir.rfind('/')
  dir = if slash >= 0: dir[0 .. slash] else: "/"
  origin & dir & relative

proc httpGet*(url: string, maxBytes = 4_000_000, timeoutMs = 15000,
              accept = "*/*"): HttpResp =
  let address = splitUrl(url)
  if address.host.len == 0:
    result.err = "bad url"
    return
  let agent = toW(UserAgent)
  let sess = WinHttpOpen(unsafeAddr agent[0], 0, nil, nil, 0)
  if sess == nil:
    result.err = "WinHttpOpen"
    return
  let tmo = timeoutMs.int32
  discard WinHttpSetTimeouts(sess, tmo, tmo, tmo, tmo)
  let whost = toW(address.host)
  let conn = WinHttpConnect(sess, unsafeAddr whost[0], address.port.uint16, 0)
  if conn == nil:
    result.err = "connect"
    discard WinHttpCloseHandle(sess)
    return
  let verb = toW("GET")
  let wpath = toW(address.path)
  let req = WinHttpOpenRequest(conn, unsafeAddr verb[0], unsafeAddr wpath[0], nil, nil, nil,
                               if address.https: 0x00800000'u32 else: 0'u32)
  if req == nil:
    result.err = "open request"
    discard WinHttpCloseHandle(conn)
    discard WinHttpCloseHandle(sess)
    return
  var decomp = 3'u32      # WINHTTP_DECOMPRESSION_FLAG_ALL
  discard WinHttpSetOption(req, 118'u32, addr decomp, 4)
  let hdr = toW("Accept: " & accept & "\r\nAccept-Language: en,de;q=0.8\r\n")
  try:
    if WinHttpSendRequest(req, unsafeAddr hdr[0], 0xFFFFFFFF'u32, nil, 0, 0, 0) == 0 or
       WinHttpReceiveResponse(req, nil) == 0:
      result.err = "request failed"
    else:
      var status = 0'u32
      var size = 4'u32
      discard WinHttpQueryHeaders(req, 19'u32 or 0x20000000'u32, nil, addr status, addr size, nil)
      result.status = status.int
      var buf = newString(32768)
      while result.body.len < maxBytes:
        var got = 0'u32
        if WinHttpReadData(req, addr buf[0], buf.len.uint32, addr got) == 0 or got == 0: break
        let oldLength = result.body.len
        result.body.setLen(oldLength + got.int)
        copyMem(addr result.body[oldLength], addr buf[0], got.int)
      result.ok = status >= 200 and status < 300
      if not result.ok: result.err = "http " & $status
  finally:
    discard WinHttpCloseHandle(req)
    discard WinHttpCloseHandle(conn)
    discard WinHttpCloseHandle(sess)
