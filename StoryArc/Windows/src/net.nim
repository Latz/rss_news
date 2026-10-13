## Background feed fetching through feedcore (WinHTTP backend: system TLS/proxy, gzip/deflate/brotli).
## Workers parse the feed themselves and hand the main thread a plain-text
## payload (store line format) through a shared-heap buffer, so no Nim heap
## objects cross threads.
import std/tables
import winim/lean
import feedcore/http
import rss

const WM_FEED* = WM_APP + 1

type
  FetchJob* = object
    hwnd*: HWND
    feed*: int
    url*: array[600, char]
    pending*: ptr int

proc scrub(s: string): string =
  result = s
  for c in result.mitems:
    if c in {'\t', '\n', '\r'}: c = ' '

proc worker(job: ptr FetchJob) {.thread.} =
  var payload = ""
  try:
    let session = openSession("StoryArc/1.0")
    defer: closeSession(session)
    let resp = httpGet(session, $cast[cstring](addr job.url[0]), 20000)
    let items = if resp.statusCode == 200: parseFeed(resp.body, resp.headers.getOrDefault("content-type")) else: @[]
    for it in items:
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
