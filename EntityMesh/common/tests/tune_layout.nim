## Developer tool: lays out the graph of a COPY of a matrix.db until it sleeps and prints layout quality numbers.
##   nim c -r -d:release tests/tune_layout.nim <copy of matrix.db>
import std/[os, times, math, algorithm]
import entitymesh/[store, model, graph]

let path = paramStr(1)
var s = openStore(path)
let now = getTime().toUnix
discard s.analyze(now)
let snap = s.loadSnapshot(now)
var g: Graph
g.setSnapshot(snap)
let t0 = epochTime()
var ticks = 0
while g.tick(now) and ticks < 5000:
  inc ticks
  if ticks in [50, 100, 200, 400, 600, 800]: echo "  tick ", ticks, " energy ", g.energy
  if ticks == 600:
    var idx: seq[int]
    for i in 0 ..< g.n: idx.add i
    idx.sort(proc(a, b: int): int = cmp(g.vx[b]^2 + g.vy[b]^2, g.vx[a]^2 + g.vy[a]^2))
    var deg = newSeq[int](g.n)
    for e in g.edges:
      inc deg[e.a]
      inc deg[e.b]
    for i in idx[0 ..< 8]: echo "    fast ", g.info[i].name, " speed ", sqrt(g.vx[i]^2 + g.vy[i]^2), " deg ", deg[i], " pos ", g.x[i], ",", g.y[i]
    var tot = 0.0
    for i in 0 ..< g.n: tot += g.vx[i]^2 + g.vy[i]^2
    var top = 0.0
    for i in idx[0 ..< 8]: top += g.vx[i]^2 + g.vy[i]^2
    echo "    share of energy in the 8 fastest: ", top / tot
echo "nodes ", g.n, " edges ", g.edges.len, "  ticks to sleep ", ticks, "  (", int((epochTime() - t0) * 1000), " ms)  k=", g.k
# nearest neighbour distance, overlaps, outliers
var nn: seq[float32]
var overlaps = 0
for i in 0 ..< g.n:
  var best = high(float32)
  for j in 0 ..< g.n:
    if i == j: continue
    let d = sqrt((g.x[i] - g.x[j])^2 + (g.y[i] - g.y[j])^2)
    best = min(best, d)
    if j > i and d < (nodeRadius(g.info[i].mentions) + nodeRadius(g.info[j].mentions)): inc overlaps
  nn.add best
nn.sort()
echo "nearest neighbour: median ", nn[nn.len div 2], "  p10 ", nn[nn.len div 10], "  (k=", g.k, ")  overlapping pairs ", overlaps
var xs, ys: seq[float32]
for i in 0 ..< g.n: (xs.add g.x[i]; ys.add g.y[i])
xs.sort(); ys.sort()
let q = proc (v: seq[float32], f: float): float32 = v[int(float(v.len - 1) * f)]
echo "x p2..p98: ", q(xs, 0.02), " .. ", q(xs, 0.98), "   full ", xs[0], " .. ", xs[^1]
echo "y p2..p98: ", q(ys, 0.02), " .. ", q(ys, 0.98), "   full ", ys[0], " .. ", ys[^1]
s.close()
