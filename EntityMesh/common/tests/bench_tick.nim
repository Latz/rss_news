## Developer tool: milliseconds of the layout hot paths on a database (e.g. one from make_stress_db).
##   nim c -r -d:release tests/bench_tick.nim <db> [maxNodes] [unix time]
## The checksum of the positions after 60 ticks (pass the same unix time to compare two builds) lets a refactoring prove that the physics did not change.
import std/[os, times, strutils]
import entitymesh/[store, model, graph]

template timeit(label: string, reps: int, body: untyped) =
  var best = high(float)
  for _ in 0 ..< reps:
    let started = epochTime()
    body
    best = min(best, epochTime() - started)
  echo label.alignLeft(34), formatFloat(best * 1000, ffDecimal, 3), " ms"      # the fastest repetition: robust against a busy machine

import entitymesh/parrepulse
repulseThreads = (if existsEnv("EM_THREADS"): parseInt(getEnv("EM_THREADS")) else: 0)
simNodes = (if existsEnv("EM_SIM"): parseInt(getEnv("EM_SIM")) else: simNodes)
var s = openStore(paramStr(1))
let maxNodes = if paramCount() >= 2: parseInt(paramStr(2)) else: 30000
let now = if paramCount() >= 3: parseBiggestInt(paramStr(3)) else: getTime().toUnix
echo "now ", now
var snap: Snapshot
timeit "loadSnapshot", 1: snap = s.loadSnapshot(now, maxNodes)
var g: Graph
var inc = 5
timeit "loadSnapshot (incremental)", 8:
  inc += 5                                                 # time passes between the snapshots, as it does in the program
  discard s.loadSnapshot(now + inc, maxNodes)
timeit "setSnapshot", 1: g.setSnapshot(snap)
echo "nodes ", g.n, "  edges ", g.edges.len
for _ in 0 ..< 20: discard g.tick(now)
timeit "tick", 40: discard g.tick(now)
timeit "ensureTree (dirty)", 40:
  g.moveTo(0, g.x[0], g.y[0])
  g.ensureTree()
timeit "bounds(0.02)", 40: discard g.bounds(0.02)
timeit "pick (tree clean)", 400: discard g.pick(10, 10, 4)
timeit "pick (tree dirty, as during sim)", 40:
  g.moveTo(0, g.x[0], g.y[0])
  discard g.pick(10, 10, 4)
var h = 0'f64
for i in 0 ..< g.n: h += float64(g.x[i]) * 1.0001 + float64(g.y[i]) * 0.9999
var snap2: Snapshot
timeit "loadSnapshot (for the next)", 1: snap2 = s.loadSnapshot(now + 60, maxNodes)
timeit "setSnapshot (positions known)", 3: g.setSnapshot(snap2)
echo "checksum after ", g.ticks, " ticks: ", h
for lim in [50, 300, 3000, g.n]:
  var a, b = high(float32)
  var c, d = low(float32)
  for i in 0 ..< min(lim, g.n):
    a = min(a, g.x[i]); c = max(c, g.x[i]); b = min(b, g.y[i]); d = max(d, g.y[i])
  echo "extent of the strongest ", lim, ": ", formatFloat(c - a, ffDecimal, 0), " x ", formatFloat(d - b, ffDecimal, 0)
echo "bounds(0.02): ", g.bounds(0.02), "  k=", g.k
