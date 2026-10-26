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

proc PostMessageW(h: pointer, msg: uint32, wParam: uint, lParam: int): int32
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
    let metaStart = low.find("<meta", pos)
    if metaStart < 0: break
    let tagEnd = html.find('>', metaStart)
    if tagEnd < 0: break
    let tag = html[metaStart .. tagEnd]
    let lowerTag = low[metaStart .. tagEnd]
    if "og:image" in lowerTag or "twitter:image" in lowerTag:
      if "og:image:" notin lowerTag and "twitter:image:" notin lowerTag:
        let content = attrOf(tag, "content")
        if content.len > 0:
          if "og:image" in lowerTag: return resolveUrl(base, decodeEntities(content))
          if fallback.len == 0: fallback = resolveUrl(base, decodeEntities(content))
    pos = tagEnd
  fallback

proc push[T](queue: var seq[T], value: sink T, msg: uint32) =
  acquire(gLock)
  queue.add value
  release(gLock)
  discard PostMessageW(gHwnd, msg, 0, 0)

proc workerMain(id: int) {.thread.} =
  {.cast(gcsafe).}:
    workerComInit()
    while true:
      var kind = 0
      var feedJob: FeedDef
      var imageJob: ImageJob
      acquire(gLock)
      while gFeedJobs.len == 0 and gImgJobs.len == 0: wait(gCond, gLock)
      if gFeedJobs.len > 0:
        feedJob = gFeedJobs[0]
        gFeedJobs.delete(0)
        kind = 1
      else:
        imageJob = gImgJobs[0]
        gImgJobs.delete(0)
        kind = 2
      release(gLock)
      if kind == 1:
        var res = FeedResult(feed: feedJob)
        let fetched = fetchFeed(feedJob.url)
        res.ok = fetched.ok
        res.items = fetched.items
        res.err = fetched.err
        push(gFeedRes, res, WmFeedDone)
      else:
        var res = ImageResult(id: imageJob.id)
        var url = imageJob.imageUrl
        if url.len == 0 and imageJob.pageUrl.len > 0:
          let h = httpGet(imageJob.pageUrl, 300_000, 10000, "text/html")
          if h.body.len > 0: url = extractOg(h.body, imageJob.pageUrl)
        if url.len > 0:
          let fetched = httpGet(url, 3_000_000, 12000, "image/*")
          if fetched.ok: res.img = decodeImage(fetched.body)
        push(gImgRes, res, WmImageDone)

proc initWorkers*(hwnd: pointer) =
  gHwnd = hwnd
  initLock(gLock)
  initCond(gCond)
  for i in 0 ..< PoolSize:
    createThread(gThreads[i], workerMain, i)

proc queueFeeds*(feeds: seq[FeedDef]) =
  acquire(gLock)
  for feed in feeds: gFeedJobs.add feed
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
