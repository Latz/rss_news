## Stage 4, second half: the asynchronous PDF fetch. One worker thread takes a batch of jobs, downloads them one
## after the other over a single WinHTTP session (arXiv asks for no more than one request every few seconds, hence
## the pause) and reports each result through a channel plus one PostMessage to the UI thread. The worker never
## touches the database: the UI thread records the results.
##
## A download is accepted only if the answer is HTTP 200 and the body really starts with "%PDF-". It is written to
## `<file>.part<pid>` and renamed, so the vault never holds a half-written PDF. Responses over 16 MB are refused by the
## HTTP layer (feedcore's limit) and count as failures.
import std/[atomics, os, strutils]
import winim/lean
import feedcore/http
import ../appinfo

type
  DlJob* = object
    id*: int64
    url*, dest*: string

  DlResult* = object
    id*: int64
    ok*: bool
    path*: string
    error*: string

  DlConfig = object
    jobs: seq[DlJob]
    hwnd: int
    msg: uint32
    pauseMs: int

const
  TimeoutMs = 60_000

var
  results: Channel[DlResult]
  busy: Atomic[bool]
  stopFlag: Atomic[bool]
  worker: Thread[DlConfig]

results.open()

func isPdf*(body: string): bool =
  ## The PDF header may be preceded by a little junk; the spec allows it within the first 1024 bytes.
  body.find("%PDF-", 0, min(body.high, 1023)) >= 0

func isHttpUrl*(url: string): bool = url.startsWith("https://") or url.startsWith("http://")

proc fetchOne(session: HttpSession, job: DlJob): DlResult =
  result = DlResult(id: job.id, path: job.dest)
  try:
    if not isHttpUrl(job.url): raise newException(IOError, "not an http(s) URL")
    if fileExists(job.dest) and getFileSize(job.dest) > 0:     # already in the vault (earlier run, other source)
      result.ok = true
      return
    let resp = httpGet(session, job.url, TimeoutMs)
    if resp.statusCode != 200: raise newException(IOError, "HTTP " & $resp.statusCode)
    if not isPdf(resp.body): raise newException(IOError, "not a PDF (publisher page or paywall)")
    createDir(parentDir(job.dest))
    let part = job.dest & ".part" & $GetCurrentProcessId()
    writeFile(part, resp.body)
    moveFile(part, job.dest)
    result.ok = true
  except CatchableError as e:
    result.error = e.msg.splitLines()[0]

proc workerMain(cfg: DlConfig) {.thread.} =
  {.cast(gcsafe).}:
    var session: HttpSession
    try:
      session = openSession(appInfo().userAgent, "")
      for i, job in cfg.jobs:
        if stopFlag.load(): break
        if i > 0:                                   # be polite: pause between requests, but stay quick to stop
          var waited = 0
          while waited < cfg.pauseMs and not stopFlag.load():
            Sleep(100)
            waited += 100
        results.send(fetchOne(session, job))
        discard PostMessageW(HWND(cfg.hwnd), UINT(cfg.msg), 0, 0)
    except CatchableError as e:
      for job in cfg.jobs:                          # no session at all: every job of the batch fails
        results.send(DlResult(id: job.id, path: job.dest, error: e.msg.splitLines()[0]))
      discard PostMessageW(HWND(cfg.hwnd), UINT(cfg.msg), 0, 0)
    finally:
      if session != nil: closeSession(session)
      busy.store(false)

proc downloadsBusy*(): bool = busy.load()

proc startDownloads*(jobs: seq[DlJob], hwnd: int, msg: uint32, pauseMs = 3000): bool =
  ## Starts the worker for `jobs`; false if there is nothing to do or a batch is still running (call again after
  ## it reported its results). Results arrive via `pollDownload`, announced by `msg` posted to `hwnd`.
  if jobs.len == 0 or busy.exchange(true): return false
  if worker.running: joinThread(worker)
  createThread(worker, workerMain, DlConfig(jobs: jobs, hwnd: hwnd, msg: msg, pauseMs: pauseMs))
  true

proc pollDownload*(): tuple[ok: bool, res: DlResult] =
  let (ok, download) = results.tryRecv()
  (ok, download)

proc stopDownloads*() = stopFlag.store(true)
