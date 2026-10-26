## Minimal WinHTTP GET client (system proxy aware, gzip/deflate transparent).
import std/[strutils, random, times, hashes]
import types

type HttpRes* = object
  status*: int
  body*: string
  etag*, lastMod*, err*: string

proc LoadLibraryA(n: cstring): pointer {.stdcall, dynlib: "kernel32", importc.}
proc GetProcAddress(h: pointer, n: cstring): pointer {.stdcall, dynlib: "kernel32", importc.}

type WinHttp = object
  open: proc(agent: ptr uint16, access: uint32, proxy, bypass: ptr uint16, flags: uint32): pointer {.stdcall.}
  connect: proc(sess: pointer, host: ptr uint16, port: uint16, reserved: uint32): pointer {.stdcall.}
  openRequest: proc(conn: pointer, verb, path, version, referrer: ptr uint16, accept: pointer, flags: uint32): pointer {.stdcall.}
  send: proc(req: pointer, hdrs: ptr uint16, hlen: uint32, optional: pointer, olen, total: uint32, ctx: uint): int32 {.stdcall.}
  receive: proc(req, reserved: pointer): int32 {.stdcall.}
  queryHeaders: proc(req: pointer, info: uint32, name: ptr uint16, buf: pointer, len: ptr uint32, idx: ptr uint32): int32 {.stdcall.}
  dataAvail: proc(req: pointer, n: ptr uint32): int32 {.stdcall.}
  read: proc(req: pointer, buf: pointer, n: uint32, read: ptr uint32): int32 {.stdcall.}
  close: proc(h: pointer): int32 {.stdcall.}
  timeouts: proc(h: pointer, a, b, c, d: int32): int32 {.stdcall.}
  setOption: proc(h: pointer, opt: uint32, buf: pointer, len: uint32): int32 {.stdcall.}

var api: WinHttp

proc httpPreload*(): bool =
  ## Load winhttp.dll lazily (off the startup critical path). Call once before httpGet.
  let h = LoadLibraryA("winhttp.dll")
  if h == nil: return false
  template r(f, name) = f = cast[typeof(f)](GetProcAddress(h, name))
  r(api.open, "WinHttpOpen"); r(api.connect, "WinHttpConnect"); r(api.openRequest, "WinHttpOpenRequest")
  r(api.send, "WinHttpSendRequest"); r(api.receive, "WinHttpReceiveResponse")
  r(api.queryHeaders, "WinHttpQueryHeaders"); r(api.dataAvail, "WinHttpQueryDataAvailable")
  r(api.read, "WinHttpReadData"); r(api.close, "WinHttpCloseHandle")
  r(api.timeouts, "WinHttpSetTimeouts"); r(api.setOption, "WinHttpSetOption")
  api.open != nil

proc lastErr(): uint32 {.stdcall, dynlib: "kernel32", importc: "GetLastError".}

const
  QueryStatus = 19'u32 or 0x20000000'u32
  QueryEtag = 54'u32
  QueryLastMod = 11'u32

proc hdrStr(req: pointer, what: uint32): string =
  var buf: array[512, uint16]
  var n = uint32(sizeof(buf))
  if api.queryHeaders(req, what, nil, addr buf[0], addr n, nil) == 0: return ""
  for i in 0 ..< int(n div 2):
    if buf[i] == 0: break
    if buf[i] < 128: result.add char(buf[i])

proc splitUrl(url: string): tuple[ok, secure: bool, host, path: string, port: int] =
  result.secure = url.startsWith("https://")
  if not (result.secure or url.startsWith("http://")): return
  let rest = url[(if result.secure: 8 else: 7) .. ^1]
  let slash = rest.find({'/', '?'})
  var hostport = if slash < 0: rest else: rest[0 ..< slash]
  result.path = if slash < 0: "/" elif rest[slash] == '?': "/" & rest[slash .. ^1] else: rest[slash .. ^1]
  result.port = if result.secure: 443 else: 80
  let colon = hostport.rfind(':')
  if colon > 0:
    try: result.port = parseInt(hostport[colon + 1 .. ^1])
    except ValueError: discard
    hostport = hostport[0 ..< colon]
  result.host = hostport
  result.ok = true

const browserUas = [
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36 Edg/125.0.0.0",
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:126.0) Gecko/20100101 Firefox/126.0",
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15",
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
  "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
  "Mozilla/5.0 (X11; Linux x86_64; rv:125.0) Gecko/20100101 Firefox/125.0"]
const browserLangs = ["en-US,en;q=0.9", "en-GB,en;q=0.9", "de-DE,de;q=0.9,en;q=0.8", "ja,en-US;q=0.8,en;q=0.6", "en-US,en;q=0.5"]

proc httpGet*(url, etag, lastMod: string, maxBytes = 6_000_000): HttpRes =
  let (okUrl, secure, hostport, path, port) = splitUrl(url)
  if not okUrl:
    result.err = "unsupported scheme"
    return
  # Random browser identity per request (some sites answer 403 to unknown agents). Local Rand: safe across fetch threads.
  var rng = initRand(int64(epochTime() * 1000) xor int64(hash(url)))
  var userAgent = toW(rng.sample(browserUas))
  var sess = api.open(addr userAgent[0], 4, nil, nil, 0)   # automatic proxy (Win8.1+)
  if sess == nil: sess = api.open(addr userAgent[0], 0, nil, nil, 0)
  if sess == nil:
    result.err = "WinHttpOpen failed"
    return
  var conn, req: pointer
  defer:
    if req != nil: discard api.close(req)
    if conn != nil: discard api.close(conn)
    discard api.close(sess)
  discard api.timeouts(sess, 5000, 8000, 8000, 15000)
  var wideHost = toW(hostport)
  conn = api.connect(sess, addr wideHost[0], uint16(port), 0)
  if conn == nil:
    result.err = "connect failed"
    return
  var verb = toW("GET")
  var widePath = toW(path)
  req = api.openRequest(conn, addr verb[0], addr widePath[0], nil, nil, nil, if secure: 0x00800000'u32 else: 0'u32)
  if req == nil:
    result.err = "request failed"
    return
  var decomp = 3'u32   # gzip | deflate
  discard api.setOption(req, 118, addr decomp, 4)
  var hdr = "Accept: application/rss+xml, application/atom+xml, application/xml;q=0.9, text/xml;q=0.9, */*;q=0.5\r\n"
  if etag.len > 0: hdr.add "If-None-Match: " & etag & "\r\n"
  if lastMod.len > 0: hdr.add "If-Modified-Since: " & lastMod & "\r\n"
  var whdr = toW(hdr)
  if api.send(req, addr whdr[0], uint32(whdr.len - 1), nil, 0, 0, 0) == 0 or
     api.receive(req, nil) == 0:
    result.err = "network error " & $lastErr()
    return
  var status = 0'u32
  var size = 4'u32
  discard api.queryHeaders(req, QueryStatus, nil, addr status, addr size, nil)
  result.status = int(status)
  result.etag = hdrStr(req, QueryEtag)
  result.lastMod = hdrStr(req, QueryLastMod)
  if status == 304: return
  if status < 200 or status >= 300:
    result.err = "HTTP " & $status
    return
  var chunk = newString(32768)
  while result.body.len < maxBytes:
    var avail = 0'u32
    if api.dataAvail(req, addr avail) == 0 or avail == 0: break
    let want = min(avail, uint32(chunk.len))
    var got = 0'u32
    if api.read(req, addr chunk[0], want, addr got) == 0 or got == 0: break
    let old = result.body.len
    result.body.setLen(old + int(got))
    copyMem(addr result.body[old], addr chunk[0], int(got))

proc httpPostJson*(url, token, body: string, insecure: bool, timeoutMs = 6000,
                   headers: openArray[(string, string)] = []): HttpRes =
  ## POST <body> as JSON with a bearer token (the external feeddaemon's /rpc, AI endpoints). `headers` are extra request
  ## headers (e.g. `x-api-key`); CR/LF in them are dropped. The body of a non-2xx answer is kept;
  ## `err` is set only when the request itself failed. `insecure` accepts an untrusted / mismatching TLS certificate.
  if api.open == nil and not httpPreload():
    result.err = "winhttp unavailable"
    return
  let (okUrl, secure, hostport, path, port) = splitUrl(url)
  if not okUrl:
    result.err = "unsupported scheme"
    return
  var userAgent = toW("SignalGrid/0.1 (RSS terminal)")
  var sess = api.open(addr userAgent[0], 4, nil, nil, 0)
  if sess == nil: sess = api.open(addr userAgent[0], 0, nil, nil, 0)
  if sess == nil:
    result.err = "WinHttpOpen failed"
    return
  var conn, req: pointer
  defer:
    if req != nil: discard api.close(req)
    if conn != nil: discard api.close(conn)
    discard api.close(sess)
  discard api.timeouts(sess, int32(timeoutMs), int32(timeoutMs), int32(timeoutMs), int32(timeoutMs))
  var wideHost = toW(hostport)
  conn = api.connect(sess, addr wideHost[0], uint16(port), 0)
  if conn == nil:
    result.err = "connect failed"
    return
  var verb = toW("POST")
  var widePath = toW(path)
  req = api.openRequest(conn, addr verb[0], addr widePath[0], nil, nil, nil, if secure: 0x00800000'u32 else: 0'u32)
  if req == nil:
    result.err = "request failed"
    return
  if secure and insecure:
    var flags = 0x100'u32 or 0x200'u32 or 0x1000'u32 or 0x2000'u32   # unknown CA, wrong usage, bad CN, bad date
    discard api.setOption(req, 31, addr flags, 4)
  var hdr = "Content-Type: application/json\r\n"
  if token.len > 0: hdr.add "Authorization: Bearer " & token & "\r\n"
  for (k, v) in headers:
    let name = k.multiReplace(("\r", ""), ("\n", ""), (":", "")).strip
    if name.len > 0: hdr.add name & ": " & v.multiReplace(("\r", ""), ("\n", "")).strip & "\r\n"
  var whdr = toW(hdr)
  let n = uint32(body.len)
  if api.send(req, addr whdr[0], uint32(whdr.len - 1), (if n > 0: unsafeAddr body[0] else: nil), n, n, 0) == 0 or
     api.receive(req, nil) == 0:
    result.err = "network error " & $lastErr()
    return
  var status = 0'u32
  var size = 4'u32
  discard api.queryHeaders(req, QueryStatus, nil, addr status, addr size, nil)
  result.status = int(status)
  var chunk = newString(32768)
  while result.body.len < 8_000_000:
    var avail = 0'u32
    if api.dataAvail(req, addr avail) == 0 or avail == 0: break
    var got = 0'u32
    if api.read(req, addr chunk[0], min(avail, uint32(chunk.len)), addr got) == 0 or got == 0: break
    let old = result.body.len
    result.body.setLen(old + int(got))
    copyMem(addr result.body[old], addr chunk[0], int(got))
