## The graph in memory and its force-directed layout (Fruchterman-Reingold forces, damped velocity integration).
##   repulsion  F_r = k^2 / d              between every pair, approximated by the quadtree (Barnes-Hut)
##   attraction F_a = d^2 / k * W          along every live edge, W = normalised effective weight
##   k = C * sqrt(Area / |V|)              the optimal node distance
## Edge weights decay with time (see model.effectiveWeight): `tick` and the renderer take the current time, edges
## below PruneTheta are neither simulated nor drawn. The layout goes to sleep when the kinetic energy has stayed
## below a threshold for a while; the UI then stops its timer and the process idles at 0% CPU.
import std/[math, tables, os]
import ./[model, quadtree, parrepulse]

var simNodes* = 3000             ## only the strongest this-many nodes are simulated; the rest are satellites (see Graph.simN)

const
  AreaPerNode = 18000'f32        ## px^2 of layout area per node
  SpacingC = 0.9'f32
  Theta = 0.9'f32                ## Barnes-Hut opening angle
  Reach = 8'f32                  ## repulsion acts up to Reach * k
  Damping = 0.60'f32
  TimeStep = 0.03'f32
  MassPerEdge = 0.25'f32         ## a hub moves slower: its many edges would otherwise whip it back and forth
  SwingK = 0.004'f32             ## nodes whose force flips direction between ticks are slowed down (ForceAtlas2 "swinging")
  Gravity = 0.06'f32             ## weak pull to the centre keeps disconnected components on screen
  SleepEnergy = 0.012'f32        ## mean squared speed (px^2 / tick^2)
  CalmTicks = 20
  MaxTicks = 1200                ## a layout that does not settle by itself is frozen after this many ticks
  StartTemp = 0.15'f32           ## x k: largest step per tick right after a full kick (Fruchterman-Reingold temperature)
  Cooling = 0.99'f32             ## the temperature shrinks by this factor per tick ...
  MinTemp = 0.35'f32             ## ... and the layout sleeps once it is down to this many pixels per tick

type
  Graph* = object
    n*: int
    simN*: int                   ## nodes 0 ..< simN are simulated (the snapshot is sorted by rank); simN ..< n are satellites
    info*: seq[NodeInfo]
    x*, y*, vx*, vy*: seq[float32]
    pinned*: seq[bool]
    radius*: seq[float32]
    baseR*: seq[float32]         ## radiusOf per node (set by setSnapshot); the UI scales it with the zoom into `radius`
    maxR*: float32               ## max of `radius`, kept up to date by setRadii
    visSat*: seq[int32]          ## satellites that carry a label in the last frame; pick only tests these ...
    visSatOk*: bool              ## ... once the UI has filled the list
    edges*: seq[EdgeInfo]
    asOf*: int64
    k*: float32
    active*: bool                ## the simulation still moves
    energy*: float32
    temp*: float32               ## px per tick a node may move at most; cools down while the layout settles
    ticks*: int                  ## ticks since the last kick
    tree: QuadTree
    treeDirty: bool              ## the tree does not describe this node set (n changed, node dragged): rebuild before use
    treeStale: bool              ## the nodes moved by at most `temp` since the tree was built: good enough for picking
    calm: int
    fx, fy, pfx, pfy, mass: seq[float32]       ## forces now / one tick ago, inertia (heavier = more edges)
    adjStart*, adjEdge*, adjOther*: seq[int32]   ## edges of node i: adjEdge[adjStart[i] ..< adjStart[i+1]], the node at their other end in adjOther
    anchor: seq[int32]           ## satellite: the simulated node it hangs on (-1: fixed place, offX/offY are absolute)
    offX, offY: seq[float32]     ## satellite: offset from its anchor
    cand: seq[int32]
    cluster*: seq[int32]         ## per node: topic cluster (clustering.nim), -1 = none
    clusterKey*: seq[int64]      ## per cluster: entity id of its strongest member (colour basis)
    clusterTop*: seq[array[3, int32]]   ## per cluster: its three strongest nodes
    seed*: Table[int64, (float32, float32)]   ## positions of an earlier session, used by the next setSnapshot

proc nodeRadius*(mentions: int32): float32 =
  min(3.5'f32 + 2.4'f32 * ln(1'f32 + float32(mentions)), 24'f32)

proc radiusOf*(n: NodeInfo): float32 =
  ## Mentions set the size; an AI-rated entity grows or shrinks by its importance (0 -> 0.75x, 10 -> 1.25x).
  nodeRadius(n.mentions) * (if n.rated: 0.75'f32 + 0.05'f32 * n.importance else: 1'f32)

proc normWeight(w: float32): float32 =
  ## W_eff mapped to 0.4 .. 1.0 so that a faint edge still holds its nodes together and a strong one pulls harder.
  0.4'f32 + 0.6'f32 * min(1'f32, w / 6'f32)

proc kick*(g: var Graph, heat = 1'f32) =
  ## Wakes the simulation up. heat 1 = full restart (new layout), a small value only lets a few nodes rearrange.
  g.active = true
  g.calm = 0
  g.ticks = 0
  g.temp = max(g.temp, g.k * StartTemp * heat)

proc setRadii*(g: var Graph, zoom: float32) =
  ## Node discs have a screen size that grows slower than the zoom; `radius` is in world units for picking.
  let zoomRoot = sqrt(zoom)
  g.maxR = 0
  for i in 0 ..< g.n:
    let r = clamp(g.baseR[i] * zoomRoot, 3'f32, 46'f32) / zoom
    g.radius[i] = r
    g.maxR = max(g.maxR, r)

proc buildAdjacency(g: var Graph, snapshot: Snapshot) =
  ## The worker brings the adjacency along; without it (tests, other callers) it is built here.
  if snapshot.adjStart.len == g.n + 1 and snapshot.adjEdge.len == g.edges.len * 2:
    g.adjStart = snapshot.adjStart; g.adjEdge = snapshot.adjEdge; g.adjOther = snapshot.adjOther
  else:
    (g.adjStart, g.adjEdge, g.adjOther) = model.buildAdjacency(g.n, g.edges)

iterator incident*(g: Graph, i: int): int =
  ## Indices of the edges of node i.
  for q in g.adjStart[i] ..< g.adjStart[i + 1]: yield int(g.adjEdge[q])

proc other*(edge: EdgeInfo, i: int): int =
  if int(edge.a) == i: int(edge.b) else: int(edge.a)

proc sunflower(i: int, k: float32): (float32, float32) =
  let a = float32(i) * 2.3999632'f32
  let r = k * 0.9'f32 * sqrt(float32(i) + 0.5'f32)
  (r * cos(a), r * sin(a))

proc syncSatellites*(g: var Graph) =
  ## Satellites are not simulated: they ride along with their anchor.
  for s in g.simN ..< g.n:
    let a = g.anchor[s]
    if a < 0:
      g.x[s] = g.offX[s]; g.y[s] = g.offY[s]
    else:
      g.x[s] = g.x[a] + g.offX[s]; g.y[s] = g.y[a] + g.offY[s]

proc placeSatellites(g: var Graph) =
  ## Anchor = the simulated neighbour with the strongest edge (else a neighbour's anchor, else a fixed spot); siblings
  ## are spread on a sunflower spiral around the anchor, in rank order, so that they do not cover each other.
  let sat = g.n - g.simN
  g.anchor = newSeq[int32](g.n); g.offX = newSeq[float32](g.n); g.offY = newSeq[float32](g.n)
  if sat <= 0: return
  var best = newSeq[float32](g.n)
  for s in g.simN ..< g.n: g.anchor[s] = -1
  for pass in 0 ..< 3:
    for s in g.simN ..< g.n:
      if pass > 0 and g.anchor[s] >= 0: continue
      for q in g.adjStart[s] ..< g.adjStart[s + 1]:
        let j = int(g.adjOther[q])                   # the weight is only read for the few edges that can be an anchor
        let target = if j < g.simN: int32(j) elif pass > 0: g.anchor[j] else: -1'i32
        if target >= 0:
          let w = g.edges[g.adjEdge[q]].w
          if g.anchor[s] < 0 or w > best[s]:
            g.anchor[s] = target
            best[s] = w
  var count = newSeq[int32](g.simN)
  var lone = 0
  for s in g.simN ..< g.n:
    let a = g.anchor[s]
    if a < 0:
      (g.offX[s], g.offY[s]) = sunflower(g.simN + lone, g.k)
      inc lone
      continue
    let edgeCount = float32(count[a])
    inc count[a]
    let ang = edgeCount * 2.3999632'f32 + float32(a) * 0.7'f32
    let r = g.k * (0.5'f32 + 0.25'f32 * sqrt(edgeCount))
    g.offX[s] = cos(ang) * r
    g.offY[s] = sin(ang) * r
  g.syncSatellites()

proc setSnapshot*(g: var Graph, snapshot: Snapshot) =
  ## Replaces the graph; nodes that were there before keep their position, new ones start next to a neighbour.
  var old = initTable[int64, (float32, float32)]()
  for i in 0 ..< g.n: old[g.info[i].id] = (g.x[i], g.y[i])
  for id, pos in g.seed:
    if id notin old: old[id] = pos
  g.seed.clear()
  g.n = snapshot.nodes.len
  g.simN = min(g.n, max(simNodes, 1))
  g.info = snapshot.nodes
  g.edges = snapshot.edges
  g.asOf = snapshot.asOf
  if snapshot.cluster.len == g.n:
    g.cluster = snapshot.cluster; g.clusterKey = snapshot.clusterKey; g.clusterTop = snapshot.clusterTop
  else:                                                    # a snapshot without clustering (tests): no clusters
    g.cluster = newSeq[int32](g.n)
    for c in g.cluster.mitems: c = -1
    g.clusterKey.setLen(0); g.clusterTop.setLen(0)
  g.k = SpacingC * sqrt(AreaPerNode * float32(max(g.n, 1)) / float32(max(g.n, 1)))
  g.x = newSeq[float32](g.n); g.y = newSeq[float32](g.n)
  g.vx = newSeq[float32](g.n); g.vy = newSeq[float32](g.n)
  g.fx = newSeq[float32](g.n); g.fy = newSeq[float32](g.n)
  g.pfx = newSeq[float32](g.n); g.pfy = newSeq[float32](g.n)
  g.pinned = newSeq[bool](g.n)
  g.radius = newSeq[float32](g.n)
  g.baseR = newSeq[float32](g.n)
  g.maxR = 0
  g.visSat.setLen(0)
  g.visSatOk = false
  var known = newSeq[bool](g.n)
  for i in 0 ..< g.n:
    g.radius[i] = radiusOf(g.info[i])
    g.baseR[i] = g.radius[i]
    g.maxR = max(g.maxR, g.radius[i])
    if g.info[i].id in old:
      (g.x[i], g.y[i]) = old[g.info[i].id]
      known[i] = true
  g.buildAdjacency(snapshot)
  g.mass = newSeq[float32](g.n)
  for i in 0 ..< g.n: g.mass[i] = 1 + MassPerEdge * float32(g.adjStart[i + 1] - g.adjStart[i])
  var anyKnown = false
  for k in known:
    if k: anyKnown = true; break
  for i in 0 ..< g.n:
    if known[i]: continue
    if not anyKnown:                                       # nothing to hang on: skip the scan over all edges
      (g.x[i], g.y[i]) = sunflower(i, g.k)
      continue
    var sx, sy = 0'f32
    var cnt = 0
    for ei in g.incident(i):
      let j = g.edges[ei].other(i)
      if known[j]:
        sx += g.x[j]
        sy += g.y[j]
        inc cnt
    if cnt > 0:
      let a = float32(i) * 2.3999632'f32                   # deterministic scatter around the neighbours
      g.x[i] = sx / float32(cnt) + cos(a) * g.k * 0.4'f32
      g.y[i] = sy / float32(cnt) + sin(a) * g.k * 0.4'f32
    else:
      (g.x[i], g.y[i]) = sunflower(i, g.k)
  g.placeSatellites()
  g.treeDirty = true
  g.temp = 0
  var kept = 0
  for i in 0 ..< g.simN:
    if known[i]: inc kept
  g.kick(if kept > 0 and kept * 2 >= g.simN: 0.3'f32 else: 1'f32)

proc edgeWeight*(g: Graph, edge: EdgeInfo, now: int64): float32 =
  ## W_eff of the edge at `now` (the snapshot holds it at asOf; exponential decay is composable).
  edge.w * decay(float64(now - g.asOf))

proc edgeAlive*(g: Graph, edge: EdgeInfo, now: int64): bool = g.edgeWeight(edge, now) >= PruneTheta

proc ensureTree*(g: var Graph) =
  if g.treeDirty or g.treeStale:
    g.tree.build(g.x, g.y, g.simN)
    g.treeDirty = false
    g.treeStale = false

proc tick*(g: var Graph, now: int64): bool =
  ## One simulation step. Returns whether the layout is still moving (false = sleeping).
  if g.n == 0 or not g.active:
    g.active = false
    return false
  let scale = decay(float64(now - g.asOf))
  g.treeDirty = true
  g.ensureTree()
  let k2 = g.k * g.k
  repulseAll(g.tree, g.simN, g.x, g.y, g.fx, g.fy, k2, Theta, g.k * Reach, Gravity)
  for edge in g.edges:
    let w = edge.w * scale
    if w < PruneTheta: continue
    let a = int(edge.a)
    let toNode = int(edge.b)
    if a >= g.simN or toNode >= g.simN: continue
    let dx = g.x[toNode] - g.x[a]
    let dy = g.y[toNode] - g.y[a]
    let d = max(sqrt(dx * dx + dy * dy), 0.01'f32)
    let force = d / g.k * normWeight(w)                    # (d^2 / k * W) / d: the unit vector is dx/d
    g.fx[a] += dx * force; g.fy[a] += dy * force
    g.fx[toNode] -= dx * force; g.fy[toNode] -= dy * force
  let maxV = g.temp
  var ke = 0'f32
  var moving = 0
  for i in 0 ..< g.simN:
    if g.pinned[i]:
      g.vx[i] = 0; g.vy[i] = 0
      continue
    let swing = sqrt((g.fx[i] - g.pfx[i]) ^ 2 + (g.fy[i] - g.pfy[i]) ^ 2)
    let calm = 1'f32 / (1'f32 + swing * SwingK / g.mass[i])
    g.pfx[i] = g.fx[i]
    g.pfy[i] = g.fy[i]
    var vx = (g.vx[i] + g.fx[i] * TimeStep / g.mass[i]) * Damping * calm
    var vy = (g.vy[i] + g.fy[i] * TimeStep / g.mass[i]) * Damping * calm
    let speed = sqrt(vx * vx + vy * vy)
    if speed > maxV:
      vx *= maxV / speed; vy *= maxV / speed
    g.vx[i] = vx; g.vy[i] = vy
    g.x[i] += vx; g.y[i] += vy
    ke += vx * vx + vy * vy
    inc moving
  g.energy = if moving > 0: ke / float32(moving) else: 0
  inc g.ticks
  g.temp = max(MinTemp, g.temp * Cooling)
  if g.energy < SleepEnergy: inc g.calm else: g.calm = 0
  if g.calm >= CalmTicks or g.temp <= MinTemp or g.ticks >= MaxTicks:
    g.active = false
    for i in 0 ..< g.simN:
      g.vx[i] = 0
      g.vy[i] = 0
  g.syncSatellites()
  g.treeStale = true                                   # positions moved after the tree was built
  g.active

proc pick*(g: var Graph, wx, wy, slack: float32, shown: openArray[bool] = []): int =
  ## The node under the world point (wx, wy): the nearest centre among those whose disc (radius + slack) contains
  ## it, or -1. Candidates come from the quadtree; `shown` (optional) masks out hidden nodes.
  if g.n == 0: return -1
  if g.treeDirty or (g.treeStale and not g.active): g.ensureTree()
  let maxR = g.maxR
  # while the layout runs the tree is one tick old (a rebuild per mouse move would cost as much as a tick); no node
  # has moved farther than the temperature since, so widening the query by it still finds every candidate
  g.tree.query(wx, wy, maxR + slack + (if g.treeStale: g.temp * 2 else: 0'f32), g.cand)
  result = -1
  var best = high(float32)
  template test(i: int) =
    let dx = g.x[i] - wx
    let dy = g.y[i] - wy
    let d2 = dx * dx + dy * dy
    let r = g.radius[i] + slack
    if d2 <= r * r and d2 < best:
      best = d2
      result = i
  for c in g.cand:
    let i = int(c)
    if shown.len > 0 and not shown[i]: continue
    test(i)
  if shown.len > 0:                                    # satellites are not in the tree; only the visible ones count
    if g.visSatOk:
      for c in g.visSat: test(int(c))
    else:
      for i in g.simN ..< g.n:
        if shown[i]: test(i)

proc selectNth(a: var seq[float32], k: int, first = 0) =
  ## Quickselect: afterwards a[k] is what a[k] would be in the sorted array (Hoare partition, median-of-three pivot).
  var lo = first
  var hi = a.high
  while lo < hi:
    let mid = (lo + hi) shr 1
    if a[mid] < a[lo]: swap(a[mid], a[lo])
    if a[hi] < a[lo]: swap(a[hi], a[lo])
    if a[hi] < a[mid]: swap(a[hi], a[mid])
    let pivot = a[mid]
    var i = lo
    var j = hi
    while i <= j:
      while a[i] < pivot: inc i
      while a[j] > pivot: dec j
      if i <= j:
        swap(a[i], a[j])
        inc i
        dec j
    if k <= j: hi = j
    elif k >= i: lo = i
    else: return

proc bounds*(g: Graph, trim = 0'f32, first = high(int)): (float32, float32, float32, float32) =
  ## (minX, minY, maxX, maxY) of the node discs. With trim > 0 the outermost fraction of the nodes on each side is
  ## ignored (a few strays must not shrink the view of the main cluster). `first`: only the strongest nodes count
  ## (the snapshot is sorted by rank).
  if g.n == 0: return (-1, -1, 1, 1)
  let m = min(g.n, first)
  if trim > 0 and m >= 20:
    var xs = g.x[0 ..< m]
    var ys = g.y[0 ..< m]
    let lo = int(float32(m - 1) * trim)
    let hi = m - 1 - lo
    xs.selectNth(lo); xs.selectNth(hi, lo + 1)      # the second pass leaves a[lo] alone: all to its right are >= it
    ys.selectNth(lo); ys.selectNth(hi, lo + 1)
    let pad = g.maxR
    return (xs[lo] - pad, ys[lo] - pad, xs[hi] + pad, ys[hi] + pad)
  var a = high(float32)
  var b = high(float32)
  var c = low(float32)
  var d = low(float32)
  for i in 0 ..< m:
    a = min(a, g.x[i] - g.radius[i]); c = max(c, g.x[i] + g.radius[i])
    b = min(b, g.y[i] - g.radius[i]); d = max(d, g.y[i] + g.radius[i])
  (a, b, c, d)

proc moveTo*(g: var Graph, i: int, x, y: float32) =
  g.x[i] = x
  g.y[i] = y
  g.treeDirty = true
  if i < g.simN: g.syncSatellites()

# ---- positions between sessions: the next start shows the settled layout at once instead of unfolding it again
proc saveLayout*(g: Graph, path: string) =
  if g.n == 0: return
  var data = newString(g.n * 16)
  for i in 0 ..< g.n:
    var id = g.info[i].id
    var x = g.x[i]
    var y = g.y[i]
    copyMem(addr data[i * 16], addr id, 8)
    copyMem(addr data[i * 16 + 8], addr x, 4)
    copyMem(addr data[i * 16 + 12], addr y, 4)
  try:
    createDir(path.parentDir)
    writeFile(path, data)
  except CatchableError: discard

proc loadLayout*(path: string): Table[int64, (float32, float32)] =
  var data = ""
  try: data = readFile(path)
  except CatchableError: return
  for i in 0 ..< data.len div 16:
    var id: int64
    var x, y: float32
    copyMem(addr id, unsafeAddr data[i * 16], 8)
    copyMem(addr x, unsafeAddr data[i * 16 + 8], 4)
    copyMem(addr y, unsafeAddr data[i * 16 + 12], 4)
    if not (x.isNaN or y.isNaN): result[id] = (x, y)
