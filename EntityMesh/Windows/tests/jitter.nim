## Developer tool: how much do nodes zigzag while the layout runs? (path length / net displacement over 30 ticks)
import std/[os, times, math, algorithm]
import entitymesh/[store, model, graph]
var s = openStore(paramStr(1))
let now = getTime().toUnix
discard s.analyze(now)
var g: Graph
g.setSnapshot(s.loadSnapshot(now))
var deg = newSeq[int](g.n)
for e in g.edges:
  inc deg[e.a]
  inc deg[e.b]
for phase in [0, 40, 120, 250]:
  while g.ticks < phase: discard g.tick(now)
  let x0 = g.x
  let y0 = g.y
  var path = newSeq[float32](g.n)
  var px = g.x
  var py = g.y
  for t in 0 ..< 30:
    discard g.tick(now)
    for i in 0 ..< g.n:
      path[i] += sqrt((g.x[i] - px[i])^2 + (g.y[i] - py[i])^2)
      px[i] = g.x[i]; py[i] = g.y[i]
  var ratios: seq[float32]
  var step = 0'f32
  for i in 0 ..< g.n:
    let net = sqrt((g.x[i] - x0[i])^2 + (g.y[i] - y0[i])^2)
    if deg[i] >= 8: ratios.add path[i] / max(net, 1'f32)
    step += path[i] / 30
  ratios.sort()
  echo "tick ", phase, "  temp ", g.temp, "  mean px/tick ", step / float32(g.n), "  hub zigzag (path/net) median ", ratios[ratios.len div 2], " p90 ", ratios[ratios.len * 9 div 10]
