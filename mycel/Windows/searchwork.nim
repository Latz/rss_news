## Such-Worker: baut und layoutet das Treffer-Subnetz in einem eigenen Thread, damit die
## UI beim Tippen nicht einfriert. Es zaehlt immer nur der neueste Auftrag; aeltere,
## noch nicht begonnene Auftraege werden uebersprungen, fertige tragen ihre Generation.
import std/[atomics, os, tables]
import aging, graph, layout, queues

type
  SearchJob* = object
    gen*: int
    recs*: seq[ArticleRec]
    attention*: Table[int64, float32]
    params*: GraphParams
    now*: int64
    rotDays*: int
    maxRot*: float32       ## Treffer "erwachen": nie staerker verrottet

  SearchDone* = object
    gen*: int
    graph*: Graph

  SearchCtx = object
    jobs: ptr SafeQueue[SearchJob]
    done: ptr SafeQueue[SearchDone]
    stop: ptr Atomic[bool]

  Searcher* = object
    thread: Thread[SearchCtx]
    ctx: SearchCtx

proc buildSearchGraph*(job: SearchJob): Graph =
  ## Teilgraph der Treffer samt Alterung und frischem Layout.
  result = buildGraph(job.recs, job.params, job.attention)
  result.applyAging(job.now, job.rotDays)
  for n in result.nodes.mitems:
    n.rot = min(n.rot, job.maxRot)
    n.rotShown = n.rot
  for c in result.clusters.mitems: c.rot = min(c.rot, job.maxRot)
  layoutGraph(result, initTable[int64, tuple[x, y: float32]](), 200)

proc searchMain(ctx: SearchCtx) {.thread.} =
  var job: SearchJob
  while not ctx.stop[].load:
    if not ctx.jobs.tryPop(job):
      sleep(10)
      continue
    # neuere Auftraege ueberholen den aktuellen
    var newer: SearchJob
    while ctx.jobs.tryPop(newer): job = newer
    ctx.done.push SearchDone(gen: job.gen, graph: buildSearchGraph(job))

proc startSearcher*(s: var Searcher) =
  s.ctx = SearchCtx(jobs: newSharedQueue[SearchJob](), done: newSharedQueue[SearchDone](),
    stop: createShared(Atomic[bool]))
  s.ctx.stop[].store(false)
  createThread(s.thread, searchMain, s.ctx)

proc stopSearcher*(s: var Searcher) =
  s.ctx.stop[].store(true)
  joinThread(s.thread)
  freeSharedQueue(s.ctx.jobs)
  freeSharedQueue(s.ctx.done)
  freeShared(s.ctx.stop)

proc submit*(s: Searcher, job: sink SearchJob) = s.ctx.jobs.push job

proc nextDone*(s: Searcher, res: var SearchDone): bool = s.ctx.done.tryPop(res)
