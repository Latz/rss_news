## Barnes-Hut repulsion for all nodes, spread over a small pool of worker threads.
## The tree is only read and every node writes its own force slot, so the nodes can be handed out in chunks without
## locks; each node is computed exactly as in the serial loop, so the result does not depend on the thread count.
## The pool is created on the first large tick; between ticks its threads sleep on a condition variable (0% CPU).
import std/[atomics, locks, cpuinfo]
import ./quadtree

const
  ChunkSize = 256
  MaxWorkers = 7

var
  repulseThreads* = 0            ## total threads for the repulsion (the caller counts): 0 = number of cores, 1 = serial; read once, set it before the first tick
  parMinNodes* = 2000            ## smaller graphs run serially: waking the pool would cost more than it saves

type
  Floats = ptr UncheckedArray[float32]

  Job = object
    tree: ptr QuadTree
    x, y, fx, fy: Floats
    n: int
    k2, theta, cutoff, gravity: float32
    next: Atomic[int]            ## next chunk to hand out

  Pool = object
    lock: Lock
    wake, done: Cond
    job: ptr Job
    generation: int              ## incremented once per tick; workers run when they see a new value
    pending: int                 ## workers that have not finished the current generation
    workers: int
    threads: array[MaxWorkers, Thread[ptr Pool]]

var pool: ptr Pool

proc work(j: ptr Job) {.gcsafe.} =
  while true:
    let first = j.next.fetchAdd(ChunkSize)
    if first >= j.n: break
    for i in first ..< min(first + ChunkSize, j.n):
      var fx, fy = 0'f32
      j.tree[].repulse(i, j.x[i], j.y[i], j.k2, j.theta, j.cutoff, fx, fy)
      j.fx[i] = fx - j.x[i] * j.gravity
      j.fy[i] = fy - j.y[i] * j.gravity

proc workerMain(p: ptr Pool) {.thread.} =
  var seen = 0
  while true:
    p.lock.acquire
    while p.generation == seen: p.wake.wait(p.lock)
    seen = p.generation
    let j = p.job
    p.lock.release
    work(j)
    p.lock.acquire
    dec p.pending
    if p.pending == 0: p.done.signal
    p.lock.release

proc startPool(workers: int) =
  pool = cast[ptr Pool](allocShared0(sizeof(Pool)))
  pool.lock.initLock
  pool.wake.initCond
  pool.done.initCond
  pool.workers = workers
  for i in 0 ..< workers: createThread(pool.threads[i], workerMain, pool)

proc threadCount(): int =
  if repulseThreads > 0: min(repulseThreads, MaxWorkers + 1) else: min(countProcessors(), MaxWorkers + 1)

proc repulseAll*(t: QuadTree, n: int, x, y, fx, fy: var seq[float32], k2, theta, cutoff, gravity: float32) =
  ## fx[i], fy[i] = repulsion on node i from all other nodes, minus the pull to the centre (x[i] * gravity).
  if n == 0: return
  var job = Job(tree: unsafeAddr t, x: cast[Floats](addr x[0]), y: cast[Floats](addr y[0]),
                fx: cast[Floats](addr fx[0]), fy: cast[Floats](addr fy[0]), n: n,
                k2: k2, theta: theta, cutoff: cutoff, gravity: gravity)
  let total = threadCount()
  if n < parMinNodes or total <= 1:
    work(addr job)
    return
  if pool == nil: startPool(total - 1)           # the size is fixed by the first large tick
  let p = pool
  p.lock.acquire
  p.job = addr job
  p.pending = p.workers
  inc p.generation
  p.lock.release
  p.wake.broadcast
  work(addr job)
  p.lock.acquire
  while p.pending > 0: p.done.wait(p.lock)
  p.lock.release
