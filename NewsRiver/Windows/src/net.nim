## Fetch workers (feedcore). Workers block on a semaphore (zero CPU when idle), download into
## shared-heap buffers and PostMessage the finished job to the UI thread; no Nim heap object
## ever crosses a thread boundary.
import winim/lean
import std/typedthreads
import feedcore/http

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

var session {.threadvar.}: HttpSession

proc download(url: string, job: ptr Job) =
  ## feedcore fetches (WinHTTP backend: system proxy and certificates, gzip/deflate/brotli); the body is copied to a
  ## shared-heap buffer so that no Nim heap object crosses to the UI thread. status 0 = network failure.
  try:
    if session == nil: session = openSession("NewsRiver/1.0")
    let r = httpGet(session, url, 15000)
    job.status = r.statusCode
    let n = min(r.body.len, maxBody)
    if n > 0:
      let buf = cast[ptr UncheckedArray[byte]](allocShared(n))
      copyMem(buf, unsafeAddr r.body[0], n)
      job.body = buf
      job.bodyLen = n
  except CatchableError:
    discard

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
