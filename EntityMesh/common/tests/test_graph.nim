import std/[math, times, random, sequtils, algorithm]
import unittest2
import entitymesh/[graph, quadtree, model, parrepulse]

proc snap(n: int, edges: seq[(int, int, float32)], now = 1_800_000_000'i64): Snapshot =
  result.asOf = now
  for i in 0 ..< n:
    result.nodes.add NodeInfo(id: int64(i + 1), name: "n" & $i, kind: EntityType(i mod 5), mentions: int32(2 + i mod 7))
  for (a, b, w) in edges:
    result.edges.add EdgeInfo(a: int32(a), b: int32(b), w: w, kind: rkCo)

proc dist(graph: Graph, first, second: int): float32 = sqrt((graph.x[first] - graph.x[second])^2 + (graph.y[first] - graph.y[second])^2)

proc settle(graph: var Graph, now: int64, maxTicks = 2000): int =
  while graph.tick(now) and result < maxTicks: inc result

suite "quadtree":
  test "Barnes-Hut repulsion matches the exact sum":
    var random = initRand(7)
    var xs, ys: seq[float32]
    for i in 0 ..< 400:
      xs.add float32(random.rand(1000.0) - 500); ys.add float32(random.rand(800.0) - 400)
    var tree: QuadTree
    tree.build(xs, ys, xs.len)
    var worst = 0.0
    for i in 0 ..< 400:
      var fx, fy = 0'f32
      tree.repulse(i, xs[i], ys[i], 100 * 100, 0.7, 1e9, fx, fy)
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
    var tree: QuadTree
    tree.build(xs, ys, 4)
    var fx, fy = 0'f32
    tree.repulse(0, 0, 0, 1, 0, 1e9, fx, fy)
    var ex, ey = 0.0
    for j in 1 .. 3:
      let d2 = float(xs[j] ^ 2 + ys[j] ^ 2)
      ex -= float(xs[j]) / d2; ey -= float(ys[j]) / d2
    check abs(fx - ex) < 1e-5 and abs(fy - ey) < 1e-5

  test "coincident points do not hang or produce NaN":
    let xs = newSeqWith(50, 3'f32)
    let ys = newSeqWith(50, 4'f32)
    var tree: QuadTree
    tree.build(xs, ys, 50)
    var fx, fy = 0'f32
    tree.repulse(10, 3, 4, 100, 0.9, 1e9, fx, fy)
    check not fx.isNaN and not fy.isNaN

  test "query returns the points near a spot":
    var xs, ys: seq[float32]
    for i in 0 ..< 100: (xs.add float32(i * 10); ys.add float32(i mod 10))
    var tree: QuadTree
    tree.build(xs, ys, 100)
    var found: seq[int32]
    tree.query(500, 0, 12, found)
    check 50 in found

  test "the bottom-up build finds every point, also with coincident ones":
    var random = initRand(3)
    var xs, ys: seq[float32]
    for i in 0 ..< 2000:
      xs.add float32(random.rand(500.0)); ys.add float32(random.rand(500.0))
    for i in 0 ..< 30: (xs.add 123.5'f32; ys.add 77.25'f32)         # a pile of identical positions
    var tree: QuadTree
    tree.build(xs, ys, xs.len)
    var found: seq[int32]
    for i in 0 ..< 2000:
      tree.query(xs[i], ys[i], 0.01, found)
      check int32(i) in found
    var fx, fy = 0'f32
    tree.repulse(2000, 123.5, 77.25, 100 * 100, 0.7, 1e9, fx, fy)
    check not (fx.isNaN or fy.isNaN)

suite "graph":
  let now = 1_800_000_000'i64

  test "connected nodes end up closer than unconnected ones, and the layout falls asleep":
    # two triangles, not connected to each other
    var graph: Graph
    graph.setSnapshot(snap(6, @[(0, 1, 3'f32), (1, 2, 3'f32), (0, 2, 3'f32), (3, 4, 3'f32), (4, 5, 3'f32), (3, 5, 3'f32)]))
    let ticks = graph.settle(now)
    check ticks < 900
    check not graph.active
    check graph.dist(0, 1) < graph.dist(0, 3)
    check graph.dist(3, 4) < graph.dist(2, 4)
    for i in 0 ..< graph.n: check (not graph.x[i].isNaN) and (not graph.y[i].isNaN)
    # spacing around the optimal distance k
    check graph.dist(0, 1) > graph.k * 0.2 and graph.dist(0, 1) < graph.k * 2.5

  test "stronger edges pull closer":
    var graph: Graph
    graph.setSnapshot(snap(5, @[(0, 1, 6'f32), (0, 2, 0.5'f32), (0, 3, 0.5'f32), (0, 4, 0.5'f32)]))
    discard graph.settle(now)
    check graph.dist(0, 1) < graph.dist(0, 2)

  test "decayed edges stop acting and are not alive":
    let snapshot = snap(2, @[(0, 1, 1'f32)])
    var graph: Graph
    graph.setSnapshot(snapshot)
    check graph.edgeAlive(graph.edges[0], now)
    check abs(graph.edgeWeight(graph.edges[0], now + 14 * 86400) - 0.5'f32) < 1e-3
    check not graph.edgeAlive(graph.edges[0], now + 60 * 86400)

  test "a new snapshot keeps the positions of known nodes and places new ones next to their neighbours":
    var graph: Graph
    graph.setSnapshot(snap(4, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32)]))
    discard graph.settle(now)
    let (x1, y1) = (graph.x[1], graph.y[1])
    var secondSnapshot = snap(5, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32), (4, 3, 2'f32)])
    graph.setSnapshot(secondSnapshot)
    check graph.x[1] == x1 and graph.y[1] == y1
    check graph.active
    check graph.dist(4, 3) < graph.k * 1.0

  test "pinned nodes stay, picking uses the quadtree":
    var graph: Graph
    graph.setSnapshot(snap(3, @[(0, 1, 3'f32), (1, 2, 3'f32)]))
    graph.pinned[0] = true
    graph.moveTo(0, 500, 500)
    discard graph.settle(now)
    check graph.x[0] == 500 and graph.y[0] == 500
    check graph.pick(500, 500, 2) == 0
    check graph.pick(500 + graph.radius[0] + 1, 500, 0) == -1
    check graph.pick(500, 500, 2, [false, true, true]) == -1
    graph.moveTo(1, -200, 30)
    check graph.pick(-200, 30, 1) == 1                       # the tree follows moved nodes

  test "bounds with trimming equals the sorted percentiles":
    var random = initRand(5)
    for n in [20, 21, 57, 400]:
      var edges: seq[(int, int, float32)]
      var graph: Graph
      graph.setSnapshot(snap(n, edges))
      for i in 0 ..< n:
        graph.x[i] = float32(random.rand(1000.0) - 500)
        if i mod 7 == 0: graph.x[i] = graph.x[max(0, i - 1)]            # duplicates
        graph.y[i] = float32(random.rand(600.0) - 300)
      let (x0, y0, x1, y1) = graph.bounds(0.05)
      var xs = graph.x
      var ys = graph.y
      xs.sort(); ys.sort()
      let lo = int(float32(n - 1) * 0.05'f32)
      var pad = 0'f32
      for rad in graph.radius: pad = max(pad, rad)
      check x0 == xs[lo] - pad
      check x1 == xs[n - 1 - lo] + pad
      check y0 == ys[lo] - pad
      check y1 == ys[n - 1 - lo] + pad

  test "picking with the one-tick-old tree of a running layout finds the node under the cursor":
    var random = initRand(9)
    var edges: seq[(int, int, float32)]
    for i in 1 ..< 300: edges.add (i, random.rand(i - 1), 2'f32)
    var graph: Graph
    graph.setSnapshot(snap(300, edges))
    var misses = 0
    for t in 0 ..< 60:
      discard graph.tick(now)
      for i in 0 ..< graph.n:
        let picked = graph.pick(graph.x[i], graph.y[i], 2)
        if picked < 0 or dist(graph, picked, i) > graph.radius[i] + 2: inc misses
    check misses == 0

  test "empty and single-node graphs":
    var graph: Graph
    graph.setSnapshot(snap(0, @[]))
    check not graph.tick(now)
    graph.setSnapshot(snap(1, @[]))
    discard graph.settle(now)
    check graph.pick(graph.x[0], graph.y[0], 0) == 0

  test "performance: 5000 nodes, 15000 edges":
    var random = initRand(3)
    var edges: seq[(int, int, float32)]
    for i in 1 ..< 5000: edges.add (i, random.rand(i - 1), float32(1 + random.rand(3.0)))
    for i in 0 ..< 10000: edges.add (random.rand(4999), random.rand(4999), float32(0.5 + random.rand(2.0)))
    edges = edges.filterIt(it[0] != it[1])
    var graph: Graph
    graph.setSnapshot(snap(5000, edges))
    let t0 = epochTime()
    for i in 0 ..< 30: discard graph.tick(now)
    let milliseconds = (epochTime() - t0) * 1000 / 30
    echo "  ms per tick (5000 nodes, ", edges.len, " edges): ", milliseconds
    when defined(release): check milliseconds < 25            # the budget is for optimised builds (nimble test uses -d:release)

suite "parallel repulsion":
  test "worker threads give the same layout as the serial loop":
    var random = initRand(11)
    let n = 3000
    var edges: seq[(int, int, float32)]
    for i in 1 ..< n: edges.add (i, random.rand(i - 1), 3'f32)
    let snapshot = snap(n, edges)
    proc run(threads: int): Graph =
      repulseThreads = threads
      result.setSnapshot(snapshot)
      for _ in 0 ..< 30: discard result.tick(snapshot.asOf)
    let serial = run(1)
    let parallel = run(4)
    check serial.x == parallel.x
    check serial.y == parallel.y

suite "satellites":
  test "nodes beyond simNodes are placed at their anchor and ride along":
    var random = initRand(5)
    let n = 1200
    var edges: seq[(int, int, float32)]
    for i in 1 ..< n: edges.add (random.rand(i - 1), i, 3'f32)
    let snapshot = snap(n, edges)
    let saved = simNodes
    simNodes = 300
    var graph: Graph
    graph.setSnapshot(snapshot)
    check graph.simN == 300
    for _ in 0 ..< 30: discard graph.tick(snapshot.asOf)
    var worst = 0'f32
    for i in 300 ..< n:
      var a = -1
      for ei in graph.incident(i):
        let j = graph.edges[ei].other(i)
        if j < 300: a = j
      if a >= 0: worst = max(worst, graph.dist(i, a))
    check worst < 2 * graph.k
    var anchored = false                                  # a satellite follows its anchor when that node is dragged
    for i in 300 ..< n:
      for ei in graph.incident(i):
        let j = graph.edges[ei].other(i)
        if j < 300 and not anchored:
          let d = graph.dist(i, j)
          graph.moveTo(j, graph.x[j] + 40, graph.y[j])
          if abs(graph.dist(i, j) - d) < 1e-2: anchored = true
          graph.moveTo(j, graph.x[j] - 40, graph.y[j])
    check anchored
    simNodes = saved
  test "a graph within the limit is unchanged":
    let snapshot = snap(40, @[(0, 1, 3'f32), (1, 2, 3'f32)])
    var graph: Graph
    graph.setSnapshot(snapshot)
    check graph.simN == graph.n
