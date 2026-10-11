## WinHTTP fetch workers. Workers block on a semaphore (zero CPU when idle), download into
## shared-heap buffers and PostMessage the finished job to the UI thread; no Nim heap object
## ever crosses a thread boundary.
import winim/lean
import winim/inc/winhttp
import std/[typedthreads, widestrs, strutils]

const
  WM_FEED_DONE* = WM_APP + 1
  numWorkers = 4
  maxBody = 6 * 1024 * 1024

type
  Job* = object
    feedIdx*: int
    url*: cstring              # allocShared
    status*: int               # HTTP status, 0 = network failure
    body*: ptr UncheckedArray[byte]
    bodyLen*: int

var
  queue: array[512, ptr Job]
  qHead, qTail: int
  qLock: CRITICAL_SECTION
  qSem: HANDLE
  targetWnd: HWND
  workers: array[numWorkers, Thread[int]]

proc wide(s: string): seq[uint16] =
  result = newSeq[uint16](s.len + 1)
  if s.len > 0:
    discard MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), cast[LPWSTR](addr result[0]), int32(s.len))

template W(x: seq[uint16]): LPCWSTR = cast[LPCWSTR](unsafeAddr x[0])

proc download(url: string, job: ptr Job) =
  let secure = url.startsWith("https://")
  var rest = url[url.find("://") + 3 .. ^1]
  var path = "/"
  let slash = rest.find('/')
  if slash >= 0:
    path = rest[slash .. ^1]
    rest = rest[0 ..< slash]
  var port = if secure: 443 else: 80
  let colon = rest.rfind(':')
  if colon >= 0:
    try: port = parseInt(rest[colon + 1 .. ^1])
    except ValueError: discard
    rest = rest[0 ..< colon]

  let wUa = wide("NewsRiver/1.0")
  let wHost = wide(rest)
  let wPath = wide(path)
  let wGet = wide("GET")
  let wHdr = wide("Accept: application/rss+xml, application/atom+xml, application/xml, text/xml, */*;q=0.8")
  var ses = WinHttpOpen(W(wUa), 4, nil, nil, 0)   # AUTOMATIC_PROXY (Win8.1+)
  if ses == nil: ses = WinHttpOpen(W(wUa), 0, nil, nil, 0)
  if ses == nil: return
  discard WinHttpSetTimeouts(ses, 5000, 5000, 10000, 15000)
  let con = WinHttpConnect(ses, W(wHost), INTERNET_PORT(port), 0)
  if con != nil:
    let req = WinHttpOpenRequest(con, W(wGet), W(wPath), nil, nil, nil, if secure: WINHTTP_FLAG_SECURE else: 0)
    if req != nil:
      var decomp: DWORD = 3                                # gzip + deflate, transparent
      discard WinHttpSetOption(req, 118, addr decomp, 4)
      if WinHttpSendRequest(req, W(wHdr), DWORD(-1), nil, 0, 0, 0) != 0 and WinHttpReceiveResponse(req, nil) != 0:
        var code: DWORD
        var sz: DWORD = 4
        discard WinHttpQueryHeaders(req, WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER, nil, addr code, addr sz, nil)
        job.status = int(code)
        var cap = 128 * 1024
        var buf = cast[ptr UncheckedArray[byte]](allocShared(cap))
        var n = 0
        while true:
          var avail: DWORD
          if WinHttpQueryDataAvailable(req, addr avail) == 0 or avail == 0: break
          if n + int(avail) > maxBody: break
          if n + int(avail) > cap:
            cap = max(cap * 2, n + int(avail))
            buf = cast[ptr UncheckedArray[byte]](reallocShared(buf, cap))
          var got: DWORD
          if WinHttpReadData(req, addr buf[n], avail, addr got) == 0 or got == 0: break
          n += int(got)
        job.body = buf
        job.bodyLen = n
      discard WinHttpCloseHandle(req)
    discard WinHttpCloseHandle(con)
  discard WinHttpCloseHandle(ses)

proc workerMain(id: int) {.thread.} =
  {.cast(gcsafe).}:
    while true:
      discard WaitForSingleObject(qSem, INFINITE)
      EnterCriticalSection(addr qLock)
      let job = queue[qHead mod queue.len]
      inc qHead
      LeaveCriticalSection(addr qLock)
      download($job.url, job)
      PostMessageW(targetWnd, WM_FEED_DONE, 0, cast[LPARAM](job))

proc startWorkers*(hwnd: HWND) =
  targetWnd = hwnd
  InitializeCriticalSection(addr qLock)
  qSem = CreateSemaphoreW(nil, 0, 1_000_000, nil)
  for i in 0 ..< numWorkers: createThread(workers[i], workerMain, i)

proc enqueue*(feedIdx: int, url: string) =
  let job = cast[ptr Job](allocShared0(sizeof(Job)))
  job.feedIdx = feedIdx
  job.url = cast[cstring](allocShared0(url.len + 1))
  copyMem(job.url, url.cstring, url.len)
  EnterCriticalSection(addr qLock)
  queue[qTail mod queue.len] = job
  inc qTail
  LeaveCriticalSection(addr qLock)
  discard ReleaseSemaphore(qSem, 1, nil)

proc bodyString*(job: ptr Job): string =
  result = newString(job.bodyLen)
  if job.bodyLen > 0: copyMem(addr result[0], job.body, job.bodyLen)

proc free*(job: ptr Job) =
  if job.body != nil: deallocShared(job.body)
  deallocShared(job.url)
  deallocShared(job)
