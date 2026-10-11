## Background feed fetching over WinHTTP (system TLS/proxy, transparent gzip/deflate).
## Workers parse the feed themselves and hand the main thread a plain-text
## payload (store line format) through a shared-heap buffer, so no Nim heap
## objects cross threads.
import winim/lean, winim/inc/winhttp
import rss

const WM_FEED* = WM_APP + 1

type
  FetchJob* = object
    hwnd*: HWND
    feed*: int
    url*: array[600, char]
    pending*: ptr int

proc httpGet(url: string): string =
  let wurl: LPWSTR = url
  var hostBuf: array[256, WCHAR]
  var pathBuf: array[2048, WCHAR]
  var extraBuf: array[2048, WCHAR]
  var uc: URL_COMPONENTS
  uc.dwStructSize = DWORD(sizeof(uc))
  uc.lpszHostName = addr hostBuf[0]
  uc.dwHostNameLength = 255
  uc.lpszUrlPath = addr pathBuf[0]
  uc.dwUrlPathLength = 2047
  uc.lpszExtraInfo = addr extraBuf[0]
  uc.dwExtraInfoLength = 2047
  if WinHttpCrackUrl(wurl, 0, 0, addr uc) == 0: return ""
  let session = WinHttpOpen(L"StoryArc/1.0", 4, nil, nil, 0)
  if session == nil: return ""
  defer: discard WinHttpCloseHandle(session)
  discard WinHttpSetTimeouts(session, 5000, 5000, 10000, 20000)
  let conn = WinHttpConnect(session, addr hostBuf[0], uc.nPort, 0)
  if conn == nil: return ""
  defer: discard WinHttpCloseHandle(conn)
  let path = $cast[LPWSTR](addr pathBuf[0]) & $cast[LPWSTR](addr extraBuf[0])
  let wpath: LPWSTR = (if path.len == 0: "/" else: path)
  let flags = if uc.nScheme == 2: DWORD(0x00800000) else: 0 # WINHTTP_FLAG_SECURE
  let req = WinHttpOpenRequest(conn, L"GET", wpath, nil, nil, nil, flags)
  if req == nil: return ""
  defer: discard WinHttpCloseHandle(req)
  var decomp = DWORD(3) # gzip | deflate
  discard WinHttpSetOption(req, 118, addr decomp, DWORD(sizeof(decomp)))
  let hdr: LPWSTR = "Accept: application/rss+xml, application/atom+xml, application/xml, text/xml, */*"
  if WinHttpSendRequest(req, hdr, DWORD(-1), nil, 0, 0, 0) == 0: return ""
  if WinHttpReceiveResponse(req, nil) == 0: return ""
  var buf: array[32768, char]
  while result.len < 8_000_000:
    var got: DWORD
    if WinHttpReadData(req, addr buf[0], DWORD(buf.len), addr got) == 0 or got == 0: break
    let old = result.len
    result.setLen(old + int(got))
    copyMem(addr result[old], addr buf[0], int(got))

proc scrub(s: string): string =
  result = s
  for c in result.mitems:
    if c in {'\t', '\n', '\r'}: c = ' '

proc worker(job: ptr FetchJob) {.thread.} =
  var payload = ""
  try:
    let xml = httpGet($cast[cstring](addr job.url[0]))
    for it in parseFeed(xml):
      payload.add $it.ts & '\t' & $job.feed & '\t' & scrub(it.link) & '\t' & scrub(it.title) &
                  '\t' & scrub(it.summary) & '\n'
  except CatchableError:
    discard
  let mem = cast[cstring](allocShared0(payload.len + 1))
  if payload.len > 0: copyMem(mem, cstring(payload), payload.len)
  discard InterlockedDecrement(cast[ptr LONG](job.pending))
  PostMessage(job.hwnd, WM_FEED, WPARAM(job.feed), cast[LPARAM](mem))

var threads: array[64, Thread[ptr FetchJob]]
var jobs: array[64, FetchJob]
var pendingCount*: int

proc startFetch*(hwnd: HWND, urls: seq[string]) =
  ## Spawns one worker per feed (at most 64). No-op while a previous round runs.
  if pendingCount > 0: return
  let n = min(urls.len, 64)
  pendingCount = n
  for i in 0 ..< n:
    jobs[i].hwnd = hwnd
    jobs[i].feed = i
    jobs[i].pending = addr pendingCount
    zeroMem(addr jobs[i].url[0], jobs[i].url.len)
    copyMem(addr jobs[i].url[0], cstring(urls[i]), min(urls[i].len, jobs[i].url.len - 1))
    createThread(threads[i], worker, addr jobs[i])

## Takes ownership of the payload pointer delivered in WM_FEED's lParam.
proc takePayload*(lp: LPARAM): string =
  let p = cast[cstring](lp)
  result = $p
  deallocShared(p)
