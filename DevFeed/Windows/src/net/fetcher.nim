## Small worker pool: fetch + parse feeds off the UI thread, hand results back
## through a locked queue and wake the UI with a window message.
import std/[locks, tables, times, strutils]
import feedcore/[http, types as fc]
import feedparse

type
  FeedJob* = object
    url*, etag*, lastMod*: string

  FeedResult* = object
    url*, etag*, lastMod*, err*: string
    status*, ms*, bytes*: int
    parsed*: ParsedFeed

const
  WM_FETCHED* = 0x8001      # WM_APP + 1
  workerCount = 4

proc PostMessageW(h: pointer, msg: uint32, wParam, lParam: uint): int32 {.stdcall, dynlib: "user32.dll", importc.}

var session {.threadvar.}: HttpSession

var
  jobLock, resLock: Lock
  jobCond: Cond
  jobQ: seq[FeedJob]
  resQ: seq[FeedResult]
  notifyWnd: pointer
  started = false
  threads: array[workerCount, Thread[int]]

proc workerMain(id: int) {.thread.} =
  discard id
  {.cast(gcsafe).}:
    while true:
      var job: FeedJob
      acquire(jobLock)
      while jobQ.len == 0: wait(jobCond, jobLock)
      job = jobQ[0]
      jobQ.delete(0)
      release(jobLock)

      var res = FeedResult(url: job.url)
      let t0 = epochTime()
      try:
        if session == nil: session = openSession()
        let response = httpGet(session, job.url, 15000, job.etag, job.lastMod)
        res.status = response.statusCode
        res.bytes = response.body.len
        res.etag = response.headers.getOrDefault("etag")
        res.lastMod = response.headers.getOrDefault("last-modified")
        if response.statusCode == 200:
          try:
            res.parsed = parseFeed(response.body, response.headers.getOrDefault("content-type"), job.url)
          except CatchableError as e:
            res.err = "parse error: " & e.msg
        elif response.statusCode != 304:
          res.err = "HTTP " & $response.statusCode
      except CatchableError as e:
        res.err = e.msg.splitLines()[0]
      res.ms = int((epochTime() - t0) * 1000)
      acquire(resLock)
      resQ.add move(res)
      release(resLock)
      discard PostMessageW(notifyWnd, WM_FETCHED, 0, 0)

proc initFetcher*(hwnd: pointer) =
  notifyWnd = hwnd
  initLock(jobLock); initLock(resLock); initCond(jobCond)

proc enqueue*(newJobs: seq[FeedJob]) =
  {.cast(gcsafe).}:
    if not started:
      started = true
      for i in 0 ..< workerCount: createThread(threads[i], workerMain, i)
    acquire(jobLock)
    for j in newJobs: jobQ.add j
    release(jobLock)
    for _ in newJobs: signal(jobCond)

proc drainResults*(): seq[FeedResult] =
  {.cast(gcsafe).}:
    acquire(resLock)
    result = move(resQ)
    resQ = @[]
    release(resLock)
