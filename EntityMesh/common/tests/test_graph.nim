import std/[math, times, random, sequtils, algorithm]
import unittest2
import entitymesh/[graph, quadtree, model, parrepulse]

proc snap(n: int, edges: seq[(int, int, float32)], now = 1_800_000_000'i64): Snapshot =
  result.asOf = now
  for i in 0 ..< n:
    result.nodes.add NodeInfo(id: int64(i + 1), name: "n" & $i, kind: EntityType(i mod 5), mentions: int32(2 + i mod 7))
  for (a, b, w) in edges:
    result.edges.add EdgeInfo(a: int32(a), b: int32(b), w: w, kind: rkCo)

proc dist(g: Graph, a, b: int): float32 = sqrt((g.x[a] - g.x[b])^2 + (g.y[a] - g.y[b])^2)

proc settle(g: var Graph, now: int64, maxTicks = 2000): int =
  while g.tick(now) and result < maxTicks: inc result

suite "quadtree":
  test "Barnes-Hut repulsion matches the exact sum":
    var r = initRand(7)
    var xs, ys: seq[float32]
    for i in 0 ..< 400:
      xs.add float32(r.rand(1000.0) - 500); ys.add float32(r.rand(800.0) - 400)
    var t: QuadTree
    t.build(xs, ys, xs.len)
    var worst = 0.0
    for i in 0 ..< 400:
      var fx, fy = 0'f32
      t.repulse(i, xs[i], ys[i], 100 * 100, 0.7, 1e9, fx, fy)
      var ex, ey, mag = 0.0
      for j in 0 ..< 400:
        if j == i: continue
        let dx = float(xs[i] - xs[j])
        let dy = float(ys[i] - ys[j])
        let d2 = dx * dx + dy * dy
        ex += dx * 10000 / d2; ey += dy * 10000 / d2
        mag += 10000 / sqrt(d2)
      # relative to the sum of the single forces: the net force of a point in the middle is small by cancellation
      worst = max(worst, hypot(fx - ex, fy - ey) / mag)
    check worst < 0.03

  test "theta 0 is exact":
    let xs = @[0'f32, 10, 0, 7]
    let ys = @[0'f32, 0, 10, 7]
    var t: QuadTree
    t.build(xs, ys, 4)
    var fx, fy = 0'f32
    t.repulse(0, 0, 0, 1, 0, 1e9, fx, fy)
    var ex, ey = 0.0
    for j in 1 .. 3:
      let d2 = float(xs[j] ^ 2 + ys[j] ^ 2)
      ex -= float(xs[j]) / d2; ey -= float(ys[j]) / d2
    check abs(fx - ex) < 1e-5 and abs(fy - ey) < 1e-5

  test "coincident points do not hang or produce NaN":
    let xs = newSeqWith(50, 3'f32)
    let ys = newSeqWith(50, 4'f32)
    var t: QuadTree
    t.build(xs, ys, 50)
    var fx, fy = 0'f32
    t.repulse(10, 3, 4, 100, 0.9, 1e9, fx, fy)
    check not fx.isNaN and not fy.isNaN

  test "query returns the points near a spot":
    var xs, ys: seq[float32]
    for i in 0 ..< 100: (xs.add float32(i * 10); ys.add float32(i mod 10))
    var t: QuadTree
    t.build(xs, ys, 100)
    var found: seq[int32]
    t.query(500, 0, 12, found)
    check 50 in found

  test "the bottom-up build finds every point, also with coincident ones":
    var r = initRand(3)
    var xs, ys: seq[float32]
    for i in 0 ..< 2000:
      xs.add float32(r.rand(500.0)); ys.add float32(r.rand(500.0))
    for i in 0 ..< 30: (xs.add 123.5'f32; ys.add 77.25'f32)         # a pile of identical positions
    var t: QuadTree
    t.build(xs, ys, xs.len)
    var found: seq[int32]
    for i in 0 ..< 2000:
      t.query(xs[i], ys[i], 0.01, found)
      check int32(i) in found
    var fx, fy = 0'f32
    t.repulse(2000, 123.5, 77.25, 100 * 100, 0.7, 1e9, fx, fy)
    check not (fx.isNaN or fy.isNaN)

suite "graph":
  let now = 1_800_000_000'i64

  test "connected nodes end up closer than unconnected ones, and the layout falls asleep":
    # two triangles, not connected to each other
    var g: Graph
    g.setSnapshot(snap(6, @[(0, 1, 3'f32), (1, 2, 3'f32), (0, 2, 3'f32), (3, 4, 3'f32), (4, 5, 3'f32), (3, 5, 3'f32)]))
    let ticks = g.settle(now)
    check ticks < 900
    check not g.active
    check g.dist(0, 1) < g.dist(0, 3)
    check g.dist(3, 4) < g.dist(2, 4)
    for i in 0 ..< g.n: check (not g.x[i].isNaN) and (not g.y[i].isNaN)
    # spacing around the optimal distance k
    check g.dist(0, 1) > g.k * 0.2 and g.dist(0, 1) < g.k * 2.5

  test "stronger edges pull closer":
    var g: Graph
    g.setSnapshot(snap(5, @[(0, 1, 6'f32), (0, 2, 0.5'f32), (0, 3, 0.5'f32), (0, 4, 0.5'f32)]))
    discard g.settle(now)
    check g.dist(0, 1) < g.dist(0, 2)

  test "decayed edges stop acting and are not alive":
    let s = snap(2, @[(0, 1, 1'f32)])
    var g: Graph
    g.setSnapshot(s)
    check g.edgeAlive(g.edges[0], now)
    check abs(g.edgeWeight(g.edges[0], now + 14 * 86400) - 0.5'f32) < 1e-3
    check not g.edgeAlive(g.edges[0], now + 60 * 86400)

  test "a new snapshot keeps the positions of known nodes and places new ones next to their neighbours":
    var g: Graph
    g.setSnapshot(snap(4, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32)]))
    discard g.settle(now)
    let (x1, y1) = (g.x[1], g.y[1])
    var s2 = snap(5, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32), (4, 3, 2'f32)])
    g.setSnapshot(s2)
    check g.x[1] == x1 and g.y[1] == y1
    check g.active
    check g.dist(4, 3) < g.k * 1.0

  test "pinned nodes stay, picking uses the quadtree":
    var g: Graph
    g.setSnapshot(snap(3, @[(0, 1, 3'f32), (1, 2, 3'f32)]))
    g.pinned[0] = true
    g.moveTo(0, 500, 500)
    discard g.settle(now)
    check g.x[0] == 500 and g.y[0] == 500
    check g.pick(500, 500, 2) == 0
    check g.pick(500 + g.radius[0] + 1, 500, 0) == -1
    check g.pick(500, 500, 2, [false, true, true]) == -1
    g.moveTo(1, -200, 30)
    check g.pick(-200, 30, 1) == 1                       # the tree follows moved nodes

  test "bounds with trimming equals the sorted percentiles":
    var r = initRand(5)
    for n in [20, 21, 57, 400]:
      var es: seq[(int, int, float32)]
      var g: Graph
      g.setSnapshot(snap(n, es))
      for i in 0 ..< n:
        g.x[i] = float32(r.rand(1000.0) - 500)
        if i mod 7 == 0: g.x[i] = g.x[max(0, i - 1)]            # duplicates
        g.y[i] = float32(r.rand(600.0) - 300)
      let (x0, y0, x1, y1) = g.bounds(0.05)
      var xs = g.x
      var ys = g.y
      xs.sort(); ys.sort()
      let lo = int(float32(n - 1) * 0.05'f32)
      var pad = 0'f32
      for rad in g.radius: pad = max(pad, rad)
      check x0 == xs[lo] - pad
      check x1 == xs[n - 1 - lo] + pad
      check y0 == ys[lo] - pad
      check y1 == ys[n - 1 - lo] + pad

  test "picking with the one-tick-old tree of a running layout finds the node under the cursor":
    var r = initRand(9)
    var es: seq[(int, int, float32)]
    for i in 1 ..< 300: es.add (i, r.rand(i - 1), 2'f32)
    var g: Graph
    g.setSnapshot(snap(300, es))
    var misses = 0
    for t in 0 ..< 60:
      discard g.tick(now)
      for i in 0 ..< g.n:
        let p = g.pick(g.x[i], g.y[i], 2)
        if p < 0 or dist(g, p, i) > g.radius[i] + 2: inc misses
    check misses == 0

  test "empty and single-node graphs":
    var g: Graph
    g.setSnapshot(snap(0, @[]))
    check not g.tick(now)
    g.setSnapshot(snap(1, @[]))
    discard g.settle(now)
    check g.pick(g.x[0], g.y[0], 0) == 0

  test "performance: 5000 nodes, 15000 edges":
    var r = initRand(3)
    var es: seq[(int, int, float32)]
    for i in 1 ..< 5000: es.add (i, r.rand(i - 1), float32(1 + r.rand(3.0)))
    for i in 0 ..< 10000: es.add (r.rand(4999), r.rand(4999), float32(0.5 + r.rand(2.0)))
    es = es.filterIt(it[0] != it[1])
    var g: Graph
    g.setSnapshot(snap(5000, es))
    let t0 = epochTime()
    for i in 0 ..< 30: discard g.tick(now)
    let ms = (epochTime() - t0) * 1000 / 30
    echo "  ms per tick (5000 nodes, ", es.len, " edges): ", ms
    when defined(release): check ms < 25            # the budget is for optimised builds (nimble test uses -d:release)

suite "parallel repulsion":
  test "worker threads give the same layout as the serial loop":
    var r = initRand(11)
    let n = 3000
    var edges: seq[(int, int, float32)]
    for i in 1 ..< n: edges.add (i, r.rand(i - 1), 3'f32)
    let s = snap(n, edges)
    proc run(threads: int): Graph =
      repulseThreads = threads
      result.setSnapshot(s)
      for _ in 0 ..< 30: discard result.tick(s.asOf)
    let serial = run(1)
    let parallel = run(4)
    check serial.x == parallel.x
    check serial.y == parallel.y

suite "satellites":
  test "nodes beyond simNodes are placed at their anchor and ride along":
    var r = initRand(5)
    let n = 1200
    var edges: seq[(int, int, float32)]
    for i in 1 ..< n: edges.add (r.rand(i - 1), i, 3'f32)
    let s = snap(n, edges)
    let saved = simNodes
    simNodes = 300
    var g: Graph
    g.setSnapshot(s)
    check g.simN == 300
    for _ in 0 ..< 30: discard g.tick(s.asOf)
    var worst = 0'f32
    for i in 300 ..< n:
      var a = -1
      for ei in g.incident(i):
        let j = g.edges[ei].other(i)
        if j < 300: a = j
      if a >= 0: worst = max(worst, g.dist(i, a))
    check worst < 2 * g.k
    var anchored = false                                  # a satellite follows its anchor when that node is dragged
    for i in 300 ..< n:
      for ei in g.incident(i):
        let j = g.edges[ei].other(i)
        if j < 300 and not anchored:
          let d = g.dist(i, j)
          g.moveTo(j, g.x[j] + 40, g.y[j])
          if abs(g.dist(i, j) - d) < 1e-2: anchored = true
          g.moveTo(j, g.x[j] - 40, g.y[j])
    check anchored
    simNodes = saved
  test "a graph within the limit is unchanged":
    let s = snap(40, @[(0, 1, 3'f32), (1, 2, 3'f32)])
    var g: Graph
    g.setSnapshot(s)
    check g.simN == g.n
