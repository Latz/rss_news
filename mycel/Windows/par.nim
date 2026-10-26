## Minimaler parallelFor: feste Chunk-Aufteilung ueber Threads. Die Grenzen haengen nur
## von `n` und der Chunk-Zahl ab, nie vom Timing; jeder Index wird genau einmal und
## unabhaengig von den anderen verarbeitet, so bleibt das Ergebnis deterministisch.
import std/cpuinfo

type
  ChunkProc* = proc (ctx: pointer, lo, hi: int) {.nimcall, gcsafe.}
    ## Verarbeitet die Indizes lo ..< hi; `ctx` zeigt auf gemeinsame Daten.
  Job = tuple[fn: ChunkProc, ctx: pointer, lo, hi: int]

const MaxWorkers = 8

var workerLimit = 0  ## 0 = automatisch; nur zum Testen/Messen veraendern

proc setWorkerLimit*(k: int) =
  ## Begrenzt die Zahl der Threads (1 = alles sequentiell, 0 = automatisch).
  workerLimit = k

proc workerCount*(): int =
  if workerLimit > 0: workerLimit
  else: clamp(countProcessors(), 1, MaxWorkers)

proc runJob(j: Job) {.thread, nimcall.} =
  j.fn(j.ctx, j.lo, j.hi)

proc parallelFor*(n, minChunk: int, chunkProc: ChunkProc, ctx: pointer) =
  ## Ruft `fn` fuer disjunkte Bereiche von 0 ..< n auf. Unterhalb von `minChunk`
  ## je Thread laeuft alles auf dem aufrufenden Thread.
  if n <= 0: return
  let k = min(workerCount(), max(n div max(minChunk, 1), 1))
  if k <= 1:
    chunkProc(ctx, 0, n)
    return
  var threads: array[MaxWorkers, Thread[Job]]
  for worker in 1 ..< k:
    createThread(threads[worker], runJob, (fn: chunkProc, ctx: ctx, lo: n * worker div k, hi: n * (worker + 1) div k))
  chunkProc(ctx, 0, n div k)
  for worker in 1 ..< k: joinThread(threads[worker])
