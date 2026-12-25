## Loads pictures on a few background threads: from the disk cache, else over the network, then decodes them there
## (imguilite.decodeImage) into the sizes asked for -- the UI thread only uploads the pixels (createTexture), since a
## texture belongs to the window's GPU device.
## The queue is ordered by priority (lower = sooner, then first come), so pictures in view overtake those queued
## ahead; thumbnail jobs that are no longer wanted (scrolled far away) are dropped before they start.
## The cache keeps the downloaded files (`<dir>/<hash of the address>.img`), the least recently used are deleted
## beyond MaxCacheBytes.
import std/[locks, sets, os, times, algorithm, strutils]
import winim/lean
import feedcore/http
import glassui/imguilite
export Pixels   ## reader's pictures.nim keeps decoded pictures by this type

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
    thumb*, full*: bool    ## sizes wanted; a job wanted only as a thumbnail may be dropped by retainThumbs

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
  cacheDir = dir
  if dir.len > 0:
    try: createDir(dir) except OSError: cacheDir = ""

proc cacheFolder(): string =
  # nimqc:ignore(sink/cast) reason="read-only once the threads run"
  {.cast(gcsafe).}: cacheDir

proc cacheFile(url: string): string =
  var hash = 14695981039346656037'u64   # FNV-1a: stable across runs and Nim versions
  for c in url: hash = (hash xor uint64(c.uint8)) * 1099511628211'u64
  cacheFolder() / (toHex(hash) & ".img")

proc readCached(url: string): string =
  if cacheFolder().len == 0: return
  let path = cacheFile(url)
  try:
    result = readFile(path)
    setLastModificationTime(path, getTime())   # recently used: kept longest
  except CatchableError: result = ""

proc pruneCache*(limit = MaxCacheBytes) =
  ## Deletes the least recently used files beyond `limit` bytes.
  var files: seq[tuple[used: Time, size: int64, path: string]]
  for kind, path in walkDir(cacheFolder()):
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
  if cacheFolder().len == 0: return
  let path = cacheFile(url)
  try:
    writeFile(path & ".tmp", bytes)
    moveFile(path & ".tmp", path)   # a reader sees the whole file or none
  except CatchableError: return
  var prune = false
  withLock cacheLock:
    inc writes
    prune = writes mod PruneEvery == 0
  if prune: pruneCache()

# -- the queue rules, without threads (unit-tested) ----------------------------------------------

proc pickNext*(queue: seq[Job]): int =
  ## Index of the job to run next: the lowest priority, the oldest among equals; -1 for an empty queue.
  result = if queue.len > 0: 0 else: -1
  for i in 1 ..< queue.len:
    if queue[i].priority < queue[result].priority: result = i

proc mergeJob*(queue: var seq[Job], url: string, priority: int, thumb: bool, onlyRaise = false): bool =
  ## Adds a job for `url` at reading size (with `thumb` as a thumbnail), or adds that size to the job already waiting
  ## and moves it up to `priority`. `onlyRaise`: never adds. True if a job was added.
  for job in queue.mitems:
    if job.url == url:
      job.priority = min(job.priority, priority)
      if thumb: job.thumb = true else: job.full = true
      return false
  if onlyRaise: return false
  queue.add Job(url: url, priority: priority, thumb: thumb, full: not thumb)
  true

proc dropUnwanted*(queue: var seq[Job], wanted: HashSet[string]): seq[string] =
  ## Removes the thumbnail-only jobs not in `wanted`; returns their addresses.
  var kept: seq[Job]
  for job in queue:
    if not job.full and job.url notin wanted: result.add job.url
    else: kept.add job
  queue = kept

# -- the threads ------------------------------------------------------------------------------------

proc take(): Job =
  ## The next job; blocks while there is none.
  # nimqc:ignore(sink/cast) reason="guarded by lock, which the compiler cannot see for a global"
  {.cast(gcsafe).}:
    withLock lock:
      while jobs.len == 0: wait(wake, lock)
      let next = pickNext(jobs)
      result = jobs[next]
      jobs.delete(next)

proc download(session: HttpSession, url: string): string =
  ## The picture's bytes, "" when it cannot be had or is too big.
  try:
    let res = httpGet(session, url, 15_000)
    if res.statusCode == 200 and res.body.len <= MaxImageBytes: result = res.body
  except CatchableError: discard

proc work(hwnd: int) {.thread.} =
  let session = openSession("Mozilla/5.0 (Windows NT 10.0; Win64; x64) reader2/0.1")   # some image hosts refuse bare agents
  while true:
    let job = take()
    var bytes = readCached(job.url)
    let cached = bytes.len > 0
    if not cached: bytes = download(session, job.url)
    var done = Loaded(url: job.url)
    if job.thumb: done.thumb = decodeImage(bytes, ThumbWidth)
    if job.full: done.full = decodeImage(bytes, FullWidth)
    done.failed = done.thumb.data.len == 0 and done.full.data.len == 0
    if not cached and not done.failed: writeCached(job.url, bytes)
    outbox.send(done)
    discard InvalidateRect(HWND(hwnd), nil, FALSE)

proc queueImage*(hwnd: HWND, url: string, priority = 0, thumb = false, onlyRaise = false) =
  ## Queues `url` at reading size (or with `thumb` as a thumbnail), or adds that size to a job already waiting and
  ## moves it up to `priority`. `onlyRaise`: never adds a job -- for an address already asked for, which may be
  ## loading right now (not waiting any more), so adding it would load it twice.
  if url.len == 0: return
  if not running:
    initLock(lock); initCond(wake); initLock(cacheLock); outbox.open()
    for i in 0 ..< Workers: createThread(workers[i], work, int(hwnd))
    running = true
  var added = false
  withLock lock: added = jobs.mergeJob(url, priority, thumb, onlyRaise)
  if added: signal(wake)

proc retainThumbs*(wanted: HashSet[string]): seq[string] =
  ## Drops the waiting thumbnail-only jobs not in `wanted`; returns their addresses (they count as not requested again).
  if not running: return
  withLock lock: result = jobs.dropUnwanted(wanted)

proc pollImages*(limit: int): tuple[loaded: seq[Loaded], more: bool] =
  ## At most `limit` finished pictures (texture uploads per frame stay small); `more` = others are waiting.
  if not running: return
  while result.loaded.len < limit:
    let got = outbox.tryRecv()
    if not got.dataAvailable: return
    result.loaded.add got.msg
  result.more = outbox.peek() > 0
