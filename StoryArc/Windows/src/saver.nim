## articles.tsv written on a background thread: on a network share the ~7 MB write takes about a second, which froze
## the window after every daemon delivery. Jobs run in order; a daemon delivery is acknowledged only once its articles
## are on disk (the UI thread calls linkAck on `msg`), and a failed write acknowledges nothing, so the daemon delivers
## again.
import winim/lean
import model, store

type SaveJob = object
  text: string
  upTo: int64          ## daemon delivery to acknowledge once written, 0 for none

var
  jobs: Channel[SaveJob]
  done: Channel[tuple[ok: bool, upTo: int64]]
  worker: Thread[tuple[hwnd: int, msg: uint32]]
  started = false
  pending = 0          ## jobs sent and not yet collected (UI thread only)

proc body(target: tuple[hwnd: int, msg: uint32]) {.thread.} =
  while true:
    let job = jobs.recv()
    var ok = true
    try: writeArticlesText(job.text)
    except CatchableError: ok = false
    done.send (ok, job.upTo)
    if target.hwnd != 0: discard PostMessageW(cast[HWND](target.hwnd), UINT(target.msg), 0, 0)

proc startSaver*(hwnd: HWND, msg: uint32) =
  ## Once; the thread lives as long as the process.
  if started: return
  jobs.open()
  done.open()
  createThread(worker, body, (int(hwnd), msg))
  started = true

proc saveArticlesAsync*(arts: seq[Article], upTo = 0'i64) =
  ## The text is built here (a few ms), only the write moves to the thread.
  inc pending
  jobs.send SaveJob(text: articlesText(arts), upTo: upTo)

proc pollSaved*(): tuple[ok: bool, written: bool, upTo: int64] =
  ## One finished job: `written` false when the write failed.
  let received = done.tryRecv()
  if not received.dataAvailable: return
  dec pending
  (true, received.msg.ok, received.msg.upTo)

proc waitSaved*(): seq[int64] =
  ## Blocks until every job sent is written (on exit); the deliveries to acknowledge.
  while pending > 0:
    let (ok, upTo) = done.recv()
    dec pending
    if ok and upTo > 0: result.add upTo
