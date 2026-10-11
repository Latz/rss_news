## Synchronous WinHTTP GET with conditional-request support (ETag /
## Last-Modified). Meant to run on worker threads.
import std/[strutils, monotimes, times]

type
  HInet = pointer

  FetchResult* = object
    status*: int
    body*: string
    etag*, lastModified*, err*: string
    ms*: int

const
  maxBody = 8 * 1024 * 1024
  WINHTTP_FLAG_SECURE = 0x00800000'u32
  WINHTTP_QUERY_LAST_MODIFIED = 11'u32
  WINHTTP_QUERY_STATUS_CODE = 19'u32
  WINHTTP_QUERY_ETAG = 54'u32
  WINHTTP_QUERY_FLAG_NUMBER = 0x20000000'u32
  WINHTTP_OPTION_DECOMPRESSION = 118'u32

{.push stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpOpen(agent: ptr uint16, access: uint32, proxy, bypass: ptr uint16, flags: uint32): HInet
proc WinHttpConnect(h: HInet, server: ptr uint16, port: uint16, reserved: uint32): HInet
proc WinHttpOpenRequest(c: HInet, verb, path, version, referrer: ptr uint16, accept: pointer, flags: uint32): HInet
proc WinHttpSendRequest(r: HInet, headers: ptr uint16, hlen: uint32, optional: pointer, olen, total: uint32, ctx: uint): int32
proc WinHttpReceiveResponse(r: HInet, reserved: pointer): int32
proc WinHttpQueryHeaders(r: HInet, level: uint32, name: ptr uint16, buf: pointer, blen: ptr uint32, idx: ptr uint32): int32
proc WinHttpReadData(r: HInet, buf: pointer, n: uint32, read: ptr uint32): int32
proc WinHttpCloseHandle(h: HInet): int32
proc WinHttpSetOption(h: HInet, opt: uint32, buf: pointer, len: uint32): int32
proc WinHttpSetTimeouts(h: HInet, resolve, connect, send, receive: int32): int32
{.pop.}

proc GetLastError(): uint32 {.stdcall, dynlib: "kernel32.dll", importc.}

proc wide(s: string): seq[uint16] =
  result = newSeq[uint16](s.len + 1)
  for i, c in s: result[i] = uint16(ord(c))     # URLs/headers are ASCII

proc queryStr(req: HInet, level: uint32): string =
  var len = 0'u32
  discard WinHttpQueryHeaders(req, level, nil, nil, addr len, nil)
  if len < 2: return ""
  var buf = newSeq[uint16](len div 2 + 1)
  if WinHttpQueryHeaders(req, level, nil, addr buf[0], addr len, nil) == 0: return ""
  for i in 0 ..< int(len div 2):
    if buf[i] == 0: break
    result.add char(buf[i] and 0xFF)

proc httpGet*(url: string, etag = "", lastModified = ""): FetchResult =
  let t0 = getMonoTime()
  template done() = result.ms = int(inMilliseconds(getMonoTime() - t0))
  # split url
  var rest = url
  var secure = false
  if rest.startsWith("https://"): (secure = true; rest = rest[8 .. ^1])
  elif rest.startsWith("http://"): rest = rest[7 .. ^1]
  else:
    result.err = "unsupported URL scheme"; done(); return
  var path = "/"
  let slash = rest.find({'/', '?'})
  var hostport = rest
  if slash >= 0:
    hostport = rest[0 ..< slash]
    path = rest[slash .. ^1]
    if path[0] == '?': path = "/" & path
  var port = if secure: 443 else: 80
  var host = hostport
  let colon = hostport.rfind(':')
  if colon > 0:
    host = hostport[0 ..< colon]
    try: port = parseInt(hostport[colon + 1 .. ^1]) except ValueError: discard

  var agent = wide("DevFeed/0.1")
  var session = WinHttpOpen(addr agent[0], 4, nil, nil, 0)   # automatic proxy (Win 8.1+)
  if session == nil: session = WinHttpOpen(addr agent[0], 0, nil, nil, 0)
  if session == nil:
    result.err = "WinHttpOpen failed (" & $GetLastError() & ")"; done(); return
  defer: discard WinHttpCloseHandle(session)
  discard WinHttpSetTimeouts(session, 5000, 8000, 10000, 15000)
  var dec = 3'u32   # gzip | deflate
  discard WinHttpSetOption(session, WINHTTP_OPTION_DECOMPRESSION, addr dec, 4)

  var whost = wide(host)
  let conn = WinHttpConnect(session, addr whost[0], uint16(port), 0)
  if conn == nil:
    result.err = "connect failed (" & $GetLastError() & ")"; done(); return
  defer: discard WinHttpCloseHandle(conn)

  var verb = wide("GET")
  var wpath = wide(path)
  let req = WinHttpOpenRequest(conn, addr verb[0], addr wpath[0], nil, nil, nil,
                               if secure: WINHTTP_FLAG_SECURE else: 0)
  if req == nil:
    result.err = "open request failed (" & $GetLastError() & ")"; done(); return
  defer: discard WinHttpCloseHandle(req)

  var hdr = "Accept: application/atom+xml, application/rss+xml, application/xml;q=0.9, text/xml;q=0.8, */*;q=0.5\r\n"
  if etag.len > 0: hdr &= "If-None-Match: " & etag & "\r\n"
  if lastModified.len > 0: hdr &= "If-Modified-Since: " & lastModified & "\r\n"
  var whdr = wide(hdr)
  if WinHttpSendRequest(req, addr whdr[0], uint32(whdr.len - 1), nil, 0, 0, 0) == 0 or
     WinHttpReceiveResponse(req, nil) == 0:
    result.err = "request failed (error " & $GetLastError() & ")"; done(); return

  var status = 0'u32
  var slen = 4'u32
  discard WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr status, addr slen, nil)
  result.status = int(status)
  result.etag = queryStr(req, WINHTTP_QUERY_ETAG)
  result.lastModified = queryStr(req, WINHTTP_QUERY_LAST_MODIFIED)
  if status == 304: done(); return

  var chunk = newSeq[byte](16384)
  while true:
    var got = 0'u32
    if WinHttpReadData(req, addr chunk[0], 16384, addr got) == 0:
      result.err = "read failed (" & $GetLastError() & ")"; break
    if got == 0: break
    let old = result.body.len
    result.body.setLen(old + int(got))
    copyMem(addr result.body[old], addr chunk[0], got)
    if result.body.len > maxBody:
      result.err = "response too large"; break
  done()
