## Background worker pool: feed fetch+parse and og:image fetch+decode.
## Results are queued under a lock and the UI thread is woken with PostMessage.
import std/[locks, strutils]
import net, feedparse, imaging

const
  WmFeedDone* = 0x8001'u32     # WM_APP + 1
  WmImageDone* = 0x8002'u32    # WM_APP + 2
  PoolSize = 6

type
  FeedDef* = object
    name*, category*, url*: string
  FeedResult* = object
    feed*: FeedDef
    ok*: bool
    err*: string
    items*: seq[RawItem]
  ImageJob* = object
    id*, pageUrl*, imageUrl*: string
  ImageResult* = object
    id*: string
    img*: ImageData

proc PostMessageW(h: pointer, msg: uint32, wp: uint, lp: int): int32
  {.stdcall, dynlib: "user32.dll", importc.}

var
  gLock: Lock
  gCond: Cond
  gFeedJobs: seq[FeedDef]
  gImgJobs: seq[ImageJob]
  gFeedRes: seq[FeedResult]
  gImgRes: seq[ImageResult]
  gHwnd: pointer
  gThreads: array[PoolSize, Thread[int]]

proc extractOg(html, base: string): string =
  var pos = 0
  let low = html.toLowerAscii
  var fallback = ""
  while true:
    let o = low.find("<meta", pos)
    if o < 0: break
    let e = html.find('>', o)
    if e < 0: break
    let tag = html[o .. e]
    let lt = low[o .. e]
    if "og:image" in lt or "twitter:image" in lt:
      if "og:image:" notin lt and "twitter:image:" notin lt:
        let c = attrOf(tag, "content")
        if c.len > 0:
          if "og:image" in lt: return resolveUrl(base, decodeEntities(c))
          if fallback.len == 0: fallback = resolveUrl(base, decodeEntities(c))
    pos = e
  fallback

proc push[T](q: var seq[T], v: sink T, msg: uint32) =
  acquire(gLock)
  q.add v
  release(gLock)
  discard PostMessageW(gHwnd, msg, 0, 0)

proc workerMain(id: int) {.thread.} =
  {.cast(gcsafe).}:
    workerComInit()
    while true:
      var kind = 0
      var fj: FeedDef
      var ij: ImageJob
      acquire(gLock)
      while gFeedJobs.len == 0 and gImgJobs.len == 0: wait(gCond, gLock)
      if gFeedJobs.len > 0:
        fj = gFeedJobs[0]
        gFeedJobs.delete(0)
        kind = 1
      else:
        ij = gImgJobs[0]
        gImgJobs.delete(0)
        kind = 2
      release(gLock)
      if kind == 1:
        var res = FeedResult(feed: fj)
        let r = httpGet(fj.url, 5_000_000, 15000,
                        "application/rss+xml, application/atom+xml, application/xml, text/xml, */*")
        if r.ok:
          res.items = parseFeed(r.body)
          res.ok = res.items.len > 0
          if not res.ok: res.err = "no items"
        else:
          res.err = r.err
        push(gFeedRes, res, WmFeedDone)
      else:
        var res = ImageResult(id: ij.id)
        var url = ij.imageUrl
        if url.len == 0 and ij.pageUrl.len > 0:
          let h = httpGet(ij.pageUrl, 300_000, 10000, "text/html")
          if h.body.len > 0: url = extractOg(h.body, ij.pageUrl)
        if url.len > 0:
          let r = httpGet(url, 3_000_000, 12000, "image/*")
          if r.ok: res.img = decodeImage(r.body)
        push(gImgRes, res, WmImageDone)

proc initWorkers*(hwnd: pointer) =
  gHwnd = hwnd
  initLock(gLock)
  initCond(gCond)
  for i in 0 ..< PoolSize:
    createThread(gThreads[i], workerMain, i)

proc queueFeeds*(feeds: seq[FeedDef]) =
  acquire(gLock)
  for f in feeds: gFeedJobs.add f
  release(gLock)
  for _ in feeds: signal(gCond)

proc queueImage*(job: ImageJob) =
  acquire(gLock)
  gImgJobs.add job
  release(gLock)
  signal(gCond)

proc drainFeeds*(): seq[FeedResult] =
  acquire(gLock)
  result = move gFeedRes
  gFeedRes = @[]
  release(gLock)

proc drainImages*(maxN: int): seq[ImageResult] =
  acquire(gLock)
  let n = min(maxN, gImgRes.len)
  for i in 0 ..< n: result.add move gImgRes[i]
  if n > 0: gImgRes = gImgRes[n .. ^1]
  release(gLock)
