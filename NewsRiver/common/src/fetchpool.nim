## Fetch workers (feedcore). Workers sleep on a condition variable (zero CPU when idle), download into
## shared-heap buffers and tell the UI thread through platform.postUi; no Nim heap object ever crosses a thread
## boundary. The UI thread collects finished jobs with `pollDone`.
import std/[locks, typedthreads]
import feedcore/http
import uitypes, platform

const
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
  queue, doneQ: array[512, ptr Job]
  qHead, qTail, dHead, dTail: int
  lock: Lock
  cond: Cond
  workers: array[numWorkers, Thread[int]]

var session {.threadvar.}: HttpSession

proc download(url: string, job: ptr Job) =
  ## feedcore fetches (system proxy/certificates on Windows, std http + OpenSSL on Linux; gzip/deflate/brotli); the body
  ## is copied to a shared-heap buffer so that no Nim heap object crosses to the UI thread. status 0 = network failure.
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
      acquire(lock)
      while qHead == qTail: wait(cond, lock)
      let job = queue[qHead mod queue.len]
      inc qHead
      release(lock)
      download($job.url, job)
      acquire(lock)
      doneQ[dTail mod doneQ.len] = job
      inc dTail
      release(lock)
      postUi(umFeedDone)

proc startWorkers*() =
  initLock(lock)
  initCond(cond)
  for i in 0 ..< numWorkers: createThread(workers[i], workerMain, i)

proc enqueue*(feedIdx: int, url: string) =
  let job = cast[ptr Job](allocShared0(sizeof(Job)))
  job.feedIdx = feedIdx
  job.url = cast[cstring](allocShared0(url.len + 1))
  copyMem(job.url, url.cstring, url.len)
  acquire(lock)
  queue[qTail mod queue.len] = job
  inc qTail
  release(lock)
  signal(cond)

proc pollDone*(): ptr Job =
  ## A finished job (the caller `free`s it), or nil.
  acquire(lock)
  if dHead != dTail:
    result = doneQ[dHead mod doneQ.len]
    inc dHead
  release(lock)

proc bodyString*(job: ptr Job): string =
  result = newString(job.bodyLen)
  if job.bodyLen > 0: copyMem(addr result[0], job.body, job.bodyLen)

proc free*(job: ptr Job) =
  if job.body != nil: deallocShared(job.body)
  deallocShared(job.url)
  deallocShared(job)
