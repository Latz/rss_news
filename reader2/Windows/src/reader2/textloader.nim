## Loads article pages on one background thread and extracts their text (fulltext.extractText). One page at a time;
## the UI thread queues story ids and collects the results, the window is repainted when one is ready.
import std/tables
import winim/lean
import feedcore/http
import fulltext

type
  Job = object
    id: int64
    url: string        # "" ends the thread
  Done* = object
    id*: int64
    text*, error*: string
    images*: seq[string]   # the page's pictures (fulltext.pageImages)

var
  inbox: Channel[Job]
  outbox: Channel[Done]
  worker: Thread[int]
  running = false

proc work(hwnd: int) {.thread.} =
  let session = openSession("reader2/0.1")
  while true:
    let job = inbox.recv()
    if job.url.len == 0: break
    var done = Done(id: job.id)
    try:
      let res = httpGet(session, job.url, 20_000)
      if res.statusCode == 200:
        done.images = pageImages(res.body, job.url)
        done.text = extractText(res.body, res.headers.getOrDefault("content-type"), job.url, done.images)   # pictures in place
      else: done.error = "HTTP " & $res.statusCode
    except CatchableError as e:
      done.error = e.msg
    outbox.send(done)
    discard InvalidateRect(HWND(hwnd), nil, FALSE)
  closeSession(session)

proc queueText*(hwnd: HWND, id: int64, url: string) =
  # shortcut: jobs run in order and stale ones are not cancelled; when fast j-scrolling makes the reader wait, drop old jobs
  if url.len == 0: return
  if not running:
    inbox.open(); outbox.open()
    createThread(worker, work, int(hwnd))
    running = true
  inbox.send(Job(id: id, url: url))

proc pollText*(): seq[Done] =
  if not running: return
  while true:
    let got = outbox.tryRecv()
    if not got.dataAvailable: break
    result.add got.msg
