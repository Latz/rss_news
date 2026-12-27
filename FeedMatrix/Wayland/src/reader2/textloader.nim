## Linux port of reader2/Windows/src/reader2/textloader.nim (keep in step): the window is woken through win.wakeContext
## (a posted Qt event) instead of InvalidateRect.
## Loads article pages on a few background threads and extracts their text and pictures (fulltext.extractText /
## pageImages); the UI thread queues story ids and collects the results, the window is repainted when one is ready.
## A "head" job loads only the start of a page for its share image (og:image, feedcore's findPageImage): the
## thumbnail of a magazine card whose feed has no picture.
## The queue is ordered by priority (lower = sooner, then first come): the selected story overtakes pages queued
## ahead.
##
## Input:  story ids with their page address and priority.
## Output: pollText: the pages finished since the last call, with text, pictures and links or an error.
import std/[tables, locks, strutils]
import ../feedmatrix/win
import feedcore/[http, htmlsanitize]
import fulltext

const
  Workers = 3
  HeadBytes = 96_000       # a head job reads this much of the page: the <head> with its meta tags

type
  Job* = object
    id*: int64
    url*: string
    priority*: int
    head*: bool            ## only the share image of the page
  Done* = object
    id*: int64
    text*, error*: string
    images*: seq[string]   ## the page's pictures (fulltext.pageImages)
    links*: seq[string]    ## the address of each link mark in `text` (fulltext.extractText)
    head*: bool            ## a head job: only `headImage` is set
    headImage*: string     ## the page's share image, "" if none

var
  lock: Lock
  wake: Cond
  jobs: seq[Job]           # guarded by lock
  outbox: Channel[Done]
  workers: array[Workers, Thread[int]]
  running = false

# -- the queue rules, without threads (unit-tested) ----------------------------------------------

proc pickNext*(queue: seq[Job]): int =
  ## Index of the job to run next: the lowest priority, the oldest among equals; -1 for an empty queue.
  ## Input:  queue: the waiting jobs
  ## Output: the index
  result = if queue.len > 0: 0 else: -1
  for i in 1 ..< queue.len:
    if queue[i].priority < queue[result].priority: result = i

proc mergeJob*(queue: var seq[Job], job: Job, onlyRaise = false): bool =
  ## Adds `job`, or moves the job already waiting for the same story (and kind) up to its priority. `onlyRaise`: never adds. True if a job was added.
  ## Input:  queue: the waiting jobs; job, onlyRaise: as above
  ## Output: true / false as above, `queue`
  for waiting in queue.mitems:
    if waiting.id == job.id and waiting.head == job.head:
      waiting.priority = min(waiting.priority, job.priority)
      return false
  if onlyRaise: return false
  queue.add job
  true

# -- the threads ------------------------------------------------------------------------------------

proc take(): Job =
  ## The next job; blocks while there is none.
  ## Input:  none (jobs)
  ## Output: the job, no longer in `jobs`
  {.cast(gcsafe).}:
    withLock lock:
      while jobs.len == 0: wait(wake, lock)
      let next = pickNext(jobs)
      result = jobs[next]
      jobs.delete(next)

proc work(hwnd: int) {.thread.} =
  ## A loader thread: takes jobs, loads the page, extracts its text and wakes the window.
  ## Input:  hwnd: the main window
  ## Output: one Done per job in `outbox`; it never ends
  let session = openSession("reader2/0.1")
  proc get(url: string, timeoutMs: int, maxBody = 0): HttpResponse =
    ## An https page that fails (e.g. it redirects to a host that does not answer) is tried once more over plain http.
    ## Input:  url: the address; timeoutMs: time limit; maxBody: bytes to read at most, 0 = all
    ## Output: the answer; raises when both attempts fail
    try:
      result = httpGet(session, url, timeoutMs, maxBodyBytes = maxBody)
      if result.statusCode == 200 or not url.startsWith("https://"): return
    except CatchableError:
      if not url.startsWith("https://"): raise
    result = httpGet(session, "http://" & url[8 .. ^1], timeoutMs, maxBodyBytes = maxBody)
  while true:
    let job = take()
    var done = Done(id: job.id, head: job.head)
    try:
      if job.head:
        let res = get(job.url, 10_000, HeadBytes)
        if res.statusCode == 200: done.headImage = findPageImage(res.body, job.url)
        else: done.error = "HTTP " & $res.statusCode
      else:
        let res = get(job.url, 20_000)
        if res.statusCode == 200:
          done.images = pageImages(res.body, job.url)
          done.text = extractText(res.body, res.headers.getOrDefault("content-type"), job.url, done.images, done.links)   # pictures in place
        else: done.error = "HTTP " & $res.statusCode
    except CatchableError as e:
      done.error = e.msg
    outbox.send(done)
    wakeContext(hwnd)

proc queueText*(hwnd: int, id: int64, url: string, priority = 0, onlyRaise = false, head = false) =
  ## Queues the page (with `head`: only its share image) of story `id`, see mergeJob. `onlyRaise`: for a story already
  ## asked for, whose page may be loading right now (no longer waiting), so adding it would load it twice.
  ## Input:  hwnd: the main window; id, url: the story; priority: smaller = sooner; the others as above
  ## Output: the job in `jobs`; the threads started by the first call
  if url.len == 0 and not onlyRaise: return
  if not running:
    initLock(lock); initCond(wake); outbox.open()
    for i in 0 ..< Workers: createThread(workers[i], work, int(hwnd))
    running = true
  var added = false
  withLock lock:
    added = jobs.mergeJob(Job(id: id, url: url, priority: priority, head: head), onlyRaise)
  if added: signal(wake)

proc pollText*(): seq[Done] =
  ## The jobs finished since the last call.
  ## Input:  none (outbox)
  ## Output: their results
  if not running: return
  while true:
    let got = outbox.tryRecv()
    if not got.dataAvailable: break
    result.add got.msg
