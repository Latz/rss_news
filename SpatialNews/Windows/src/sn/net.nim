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
  var u = url.strip
  let h = u.find('#')
  if h >= 0: u = u[0 ..< h]
  if u.startsWith("https://"):
    result.https = true
    u = u[8 .. ^1]
  elif u.startsWith("http://"):
    u = u[7 .. ^1]
  else:
    return
  var e = u.len
  for i, c in u:
    if c in {'/', '?'}:
      e = i
      break
  var hostPort = u[0 ..< e]
  var rest = u[e .. ^1]
  if rest.len == 0 or rest[0] == '?': rest = "/" & rest
  result.path = rest
  result.port = if result.https: 443 else: 80
  let c = hostPort.rfind(':')
  if c > 0:
    try:
      result.port = parseInt(hostPort[c + 1 .. ^1])
      hostPort = hostPort[0 ..< c]
    except ValueError: discard
  result.host = hostPort

proc domainOf*(url: string): string =
  result = splitUrl(url).host.toLowerAscii
  if result.startsWith("www."): result = result[4 .. ^1]

proc resolveUrl*(base, rel: string): string =
  let r = rel.strip
  if r.len == 0: return ""
  if r.startsWith("http://") or r.startsWith("https://"): return r
  let b = splitUrl(base)
  if b.host.len == 0: return ""
  let scheme = if b.https: "https://" else: "http://"
  if r.startsWith("//"): return (if b.https: "https:" else: "http:") & r
  let origin = scheme & b.host &
    (if (b.https and b.port != 443) or (not b.https and b.port != 80): ":" & $b.port else: "")
  if r.startsWith("/"): return origin & r
  var dir = b.path
  let q = dir.find('?')
  if q >= 0: dir = dir[0 ..< q]
  let sl = dir.rfind('/')
  dir = if sl >= 0: dir[0 .. sl] else: "/"
  origin & dir & r

proc httpGet*(url: string, maxBytes = 4_000_000, timeoutMs = 15000,
              accept = "*/*"): HttpResp =
  let u = splitUrl(url)
  if u.host.len == 0:
    result.err = "bad url"
    return
  let agent = toW(UserAgent)
  let sess = WinHttpOpen(unsafeAddr agent[0], 0, nil, nil, 0)
  if sess == nil:
    result.err = "WinHttpOpen"
    return
  let tmo = timeoutMs.int32
  discard WinHttpSetTimeouts(sess, tmo, tmo, tmo, tmo)
  let whost = toW(u.host)
  let conn = WinHttpConnect(sess, unsafeAddr whost[0], u.port.uint16, 0)
  if conn == nil:
    result.err = "connect"
    discard WinHttpCloseHandle(sess)
    return
  let verb = toW("GET")
  let wpath = toW(u.path)
  let req = WinHttpOpenRequest(conn, unsafeAddr verb[0], unsafeAddr wpath[0], nil, nil, nil,
                               if u.https: 0x00800000'u32 else: 0'u32)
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
      var sz = 4'u32
      discard WinHttpQueryHeaders(req, 19'u32 or 0x20000000'u32, nil, addr status, addr sz, nil)
      result.status = status.int
      var buf = newString(32768)
      while result.body.len < maxBytes:
        var got = 0'u32
        if WinHttpReadData(req, addr buf[0], buf.len.uint32, addr got) == 0 or got == 0: break
        let o = result.body.len
        result.body.setLen(o + got.int)
        copyMem(addr result.body[o], addr buf[0], got.int)
      result.ok = status >= 200 and status < 300
      if not result.ok: result.err = "http " & $status
  finally:
    discard WinHttpCloseHandle(req)
    discard WinHttpCloseHandle(conn)
    discard WinHttpCloseHandle(sess)
