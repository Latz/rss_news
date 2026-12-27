## Linux port of reader2/Windows/src/reader2/imageloader.nim (keep in step): the window is woken through win.wakeContext
## (a posted Qt event) instead of InvalidateRect, pictures are decoded by Qt (QImage) instead of WIC.
## Loads pictures on a few background threads: from the disk cache, else over the network, then decodes them there
## (imguilite.decodeImage) into the sizes asked for -- the UI thread only uploads the pixels (createTexture), since a
## texture belongs to the window's GPU device.
## The queue is ordered by priority (lower = sooner, then first come), so pictures in view overtake those queued
## ahead.
## The cache keeps the downloaded files (`<dir>/<hash of the address>.img`), the least recently used are deleted
## beyond MaxCacheBytes.
##
## Input:  the cache folder, picture addresses with priority and wanted size.
## Output: pollImages: the decoded pictures finished since the last call, failed ones marked; the files in the cache
##         folder.
import std/[locks, os, times, algorithm, strutils]
import ../feedmatrix/win
import feedcore/http
import pixels
export Pixels   ## FeedMatrix's pictures.nim keeps decoded pictures by this type

const
  MaxImageBytes = 5_000_000
  Workers = 4
  FullWidth* = 1000        ## reading pane: pictures are decoded at most this wide
  ThumbWidth* = 320        ## magazine thumbnails
  MaxCacheBytes = 150_000_000
  PruneEvery = 40          # cache writes between two clean-ups

type
  Loaded* = object
    url*: string
    full*, thumb*: Pixels  ## the sizes asked for; empty when not asked for (or the picture is unreadable)
    failed*: bool          ## not loadable or not a picture: do not ask again
  Job* = object
    url*: string
    priority*: int
    thumb*, full*: bool    ## sizes wanted

var
  lock: Lock
  wake: Cond
  jobs: seq[Job]           # guarded by lock
  outbox: Channel[Loaded]
  workers: array[Workers, Thread[int]]
  running = false
  cacheDir: string         # set by setImageCache before the first queueImage, read-only afterwards
  cacheLock: Lock          # one clean-up at a time
  writes: int              # guarded by cacheLock

proc setImageCache*(dir: string) =
  ## Where downloaded pictures are kept ("" = no cache). Call before the first queueImage.
  ## Input:  dir: the folder, made if missing
  ## Output: cacheDir
  cacheDir = dir
  if dir.len > 0:
    try: createDir(dir) except OSError: cacheDir = ""

proc cacheFile(url: string): string =
  ## The cache file of a picture.
  ## Input:  url: the picture's address
  ## Output: its path
  var hash = 14695981039346656037'u64   # FNV-1a: stable across runs and Nim versions
  for c in url: hash = (hash xor uint64(c.uint8)) * 1099511628211'u64
  {.cast(gcsafe).}: cacheDir / (toHex(hash) & ".img")

proc readCached(url: string): string =
  ## A picture from the cache.
  ## Input:  url: the picture's address
  ## Output: the file's bytes, "" = not there
  {.cast(gcsafe).}:
    if cacheDir.len == 0: return
  let path = cacheFile(url)
  try:
    result = readFile(path)
    setLastModificationTime(path, getTime())   # recently used: kept longest
  except CatchableError: result = ""

proc pruneCache*(limit = MaxCacheBytes) =
  ## Deletes the least recently used files beyond `limit` bytes.
  ## Input:  limit: bytes the cache may keep
  ## Output: the files gone
  var files: seq[tuple[used: Time, size: int64, path: string]]
  {.cast(gcsafe).}:
    for kind, path in walkDir(cacheDir):
      if kind == pcFile and path.endsWith(".img"):
        try: files.add (getLastModificationTime(path), getFileSize(path), path)
        except CatchableError: discard
  files.sort(proc (a, b: tuple[used: Time, size: int64, path: string]): int = cmp(b.used, a.used))
  var total = 0'i64
  for file in files:
    total += file.size
    if total > limit:
      try: removeFile(file.path) except CatchableError: discard

proc writeCached(url, bytes: string) =
  ## Puts a picture into the cache; every PruneEvery-th time the cache is cleaned up.
  ## Input:  url: the picture's address; bytes: the file's bytes
  ## Output: the cache file; errors are ignored
  {.cast(gcsafe).}:
    if cacheDir.len == 0: return
  let path = cacheFile(url)
  try:
    writeFile(path & ".tmp", bytes)
    moveFile(path & ".tmp", path)   # a reader sees the whole file or none
  except CatchableError: return
  var prune = false
  {.cast(gcsafe).}:
    withLock cacheLock:
      inc writes
      prune = writes mod PruneEvery == 0
  if prune: pruneCache()

# -- the queue rules, without threads (unit-tested) ----------------------------------------------

proc pickNext*(queue: seq[Job]): int =
  ## Index of the job to run next: the lowest priority, the oldest among equals; -1 for an empty queue.
  ## Input:  queue: the waiting jobs
  ## Output: the index
  result = if queue.len > 0: 0 else: -1
  for i in 1 ..< queue.len:
    if queue[i].priority < queue[result].priority: result = i

proc mergeJob*(queue: var seq[Job], url: string, priority: int, thumb: bool, onlyRaise = false): bool =
  ## Adds a job for `url` at reading size (with `thumb` as a thumbnail), or adds that size to the job already waiting
  ## and moves it up to `priority`. `onlyRaise`: never adds. True if a job was added.
  ## Input:  queue: the waiting jobs; the others as above
  ## Output: true / false as above, `queue`
  for job in queue.mitems:
    if job.url == url:
      job.priority = min(job.priority, priority)
      if thumb: job.thumb = true else: job.full = true
      return false
  if onlyRaise: return false
  queue.add Job(url: url, priority: priority, thumb: thumb, full: not thumb)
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
  ## A loader thread: takes jobs, reads the picture from cache or network, decodes it and wakes the window.
  ## Input:  hwnd: the main window
  ## Output: one Loaded per job in `outbox`; it never ends
  let session = openSession("Mozilla/5.0 (X11; Linux x86_64) reader2/0.1")   # some image hosts refuse bare agents
  while true:
    let job = take()
    var bytes = readCached(job.url)
    let cached = bytes.len > 0
    if not cached:
      try:
        let res = httpGet(session, job.url, 15_000)
        if res.statusCode == 200 and res.body.len <= MaxImageBytes: bytes = res.body
      except CatchableError: discard
    var done = Loaded(url: job.url)
    if job.thumb: done.thumb = decodeImage(bytes, ThumbWidth)
    if job.full: done.full = decodeImage(bytes, FullWidth)
    done.failed = done.thumb.data.len == 0 and done.full.data.len == 0
    if not cached and not done.failed: writeCached(job.url, bytes)
    outbox.send(done)
    wakeContext(hwnd)

proc queueImage*(hwnd: int, url: string, priority = 0, thumb = false, onlyRaise = false) =
  ## Queues `url` at reading size (or with `thumb` as a thumbnail), or adds that size to a job already waiting and
  ## moves it up to `priority`. `onlyRaise`: never adds a job -- for an address already asked for, which may be
  ## loading right now (not waiting any more), so adding it would load it twice.
  ## Input:  hwnd: the main window; the others as above
  ## Output: the job in `jobs`; the threads started by the first call
  if url.len == 0: return
  if not running:
    initLock(lock); initCond(wake); initLock(cacheLock); outbox.open()
    for i in 0 ..< Workers: createThread(workers[i], work, int(hwnd))
    running = true
  var added = false
  withLock lock: added = jobs.mergeJob(url, priority, thumb, onlyRaise)
  if added: signal(wake)

proc pollImages*(limit: int): tuple[loaded: seq[Loaded], more: bool] =
  ## At most `limit` finished pictures (texture uploads per frame stay small); `more` = others are waiting.
  ## Input:  limit: as above
  ## Output: the pictures and `more`
  if not running: return
  while result.loaded.len < limit:
    let got = outbox.tryRecv()
    if not got.dataAvailable: return
    result.loaded.add got.msg
  result.more = outbox.peek() > 0
