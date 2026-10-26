## Growth-Layout: neue Knoten wachsen von innen nach aussen, danach kraftbasierte
## Feinabstimmung (Abstossung per Raster, Federn entlang der Kanten, Cluster-Sog).
## Rein und deterministisch; Positionen bekannter Knoten bleiben stabil.
import std/[math, tables]
import graph, par

type
  PosMap* = Table[int64, tuple[x, y: float32]]
    ## Bekannte Positionen je Artikel-ID (aus dem vorherigen Snapshot).

const
  RestLength = 46.0'f32      ## Ruhelaenge einer Kante bei Aehnlichkeit 0
  RepelRadius = 90.0'f32     ## Reichweite der Abstossung (= Rasterzelle)
  RepelForce = 600.0'f32
  SpringForce = 0.06'f32
  ClusterPull = 0.035'f32
  Gravity = 0.004'f32
  RingStep = 17.0'f32        ## Radius-Zuwachs der Startspirale
  GoldenAngle = 2.399963'f32


proc seedPositions*(graph: var Graph, prev: PosMap) =
  ## Setzt Startpositionen: bekannte Knoten behalten ihren Platz, neue wachsen
  ## aus ihrem staerksten bereits platzierten Nachbarn; Waise auf einer Spirale
  ## (aeltere innen, juengere aussen).
  var placed = newSeq[bool](graph.nodes.len)
  for i, n in graph.nodes:
    if n.id in prev:
      let previous = prev[n.id]
      graph.nodes[i].x = previous.x
      graph.nodes[i].y = previous.y
      placed[i] = true
  var rank = 0
  for i in 0 ..< graph.nodes.len:
    if placed[i]: continue
    # bester platzierter Nachbar
    var bestWeight = -1.0'f32
    var bestNeighbour = -1
    for edge in graph.edges:
      let other = if edge.a == i.int32: edge.b elif edge.b == i.int32: edge.a else: -1'i32
      if other >= 0 and placed[other] and edge.weight > bestWeight:
        bestWeight = edge.weight
        bestNeighbour = other
    let ang = hash01(graph.nodes[i].id) * 2 * PI.float32
    if bestNeighbour >= 0:
      let restLength = RestLength * (1.6'f32 - bestWeight) * 0.8'f32
      graph.nodes[i].x = graph.nodes[bestNeighbour].x + cos(ang) * restLength
      graph.nodes[i].y = graph.nodes[bestNeighbour].y + sin(ang) * restLength
    else:
      let restLength = RingStep * sqrt(float32(rank + 1))
      graph.nodes[i].x = cos(GoldenAngle * rank.float32) * restLength
      graph.nodes[i].y = sin(GoldenAngle * rank.float32) * restLength
      inc rank
    placed[i] = true

proc updateCentroids*(graph: var Graph) =
  ## Berechnet die Cluster-Schwerpunkte aus den Knotenpositionen.
  for cluster in graph.clusters.mitems:
    var sx, sy = 0.0'f32
    for member in cluster.members:
      sx += graph.nodes[member].x
      sy += graph.nodes[member].y
    let k = max(cluster.members.len, 1).float32
    cluster.cx = sx / k
    cluster.cy = sy / k

type
  RepelCtx = object
    ## Gemeinsame, nur gelesene Daten der Abstossung; geschrieben wird je Knoten i
    ## ausschliesslich fx[i]/fy[i] (disjunkte Bereiche je Thread).
    xs, ys, fx, fy: ptr UncheckedArray[float32]
    ids: ptr UncheckedArray[int64]
    cxs, cys: ptr UncheckedArray[int]       ## Rasterzelle je Knoten
    start, items: ptr UncheckedArray[int32] ## Eimer -> Knoten (Counting Sort, aufsteigend)
    mask: int

proc cellBucket(cx, cy, mask: int): int {.inline.} =
  var h = cast[uint64](cx.int64) * 0x9E3779B97F4A7C15'u64 xor
    cast[uint64](cy.int64) * 0xC2B2AE3D27D4EB4F'u64
  h = h xor (h shr 31)
  int(h and mask.uint64)

proc repelChunk(rawContext: pointer, lo, hi: int) {.nimcall, gcsafe.} =
  ## Abstossung fuer die Knoten lo ..< hi. Reihenfolge der Summanden wie im
  ## sequentiellen Ablauf (Zellen gx, gy aufsteigend; je Zelle aufsteigende Indizes).
  let context = cast[ptr RepelCtx](rawContext)
  for i in lo ..< hi:
    let cx = context.cxs[i]
    let cy = context.cys[i]
    var sx = -context.xs[i] * Gravity
    var sy = -context.ys[i] * Gravity
    for cellX in cx - 1 .. cx + 1:
      for cellY in cy - 1 .. cy + 1:
        let bucket = cellBucket(cellX, cellY, context.mask)
        for k in context.start[bucket] ..< context.start[bucket + 1]:
          let j = context.items[k].int
          if j == i or context.cxs[j] != cellX or context.cys[j] != cellY: continue
          var dx = context.xs[i] - context.xs[j]
          var dy = context.ys[i] - context.ys[j]
          var d2 = dx * dx + dy * dy
          if d2 >= RepelRadius * RepelRadius: continue
          if d2 < 0.01'f32:  # deckungsgleich: deterministisch trennen
            let angle = hash01(context.ids[i] + context.ids[j]) * 2 * PI.float32
            dx = cos(angle)
            dy = sin(angle)
            d2 = 1.0'f32
          let distance = sqrt(d2)
          let force = RepelForce * (1.0'f32 / distance - 1.0'f32 / RepelRadius)
          sx += dx / distance * force
          sy += dy / distance * force
    context.fx[i] = sx
    context.fy[i] = sy

proc relax*(graph: var Graph, iterations: int, startTemp = 14.0'f32, frozen: seq[bool] = @[]) =
  ## Fuehrt `iterations` Schritte der Kraftsimulation aus (abkuehlende Schrittweite).
  ## Knoten mit `frozen[i]` wirken auf andere, bewegen sich aber nicht.
  let n = graph.nodes.len
  if n == 0: return
  # Flache Arrays statt Node-Objekten (cache-freundlich, thread-sicher lesbar)
  var xs = newSeq[float32](n)
  var ys = newSeq[float32](n)
  var ids = newSeq[int64](n)
  for i in 0 ..< n:
    xs[i] = graph.nodes[i].x
    ys[i] = graph.nodes[i].y
    ids[i] = graph.nodes[i].id
  var fx = newSeq[float32](n)
  var fy = newSeq[float32](n)
  var cxs = newSeq[int](n)
  var cys = newSeq[int](n)
  var items = newSeq[int32](n)
  var buckets = 16
  while buckets < n * 2: buckets *= 2
  var start = newSeq[int32](buckets + 1)
  var ccx = newSeq[float32](graph.clusters.len)
  var ccy = newSeq[float32](graph.clusters.len)
  var ctx = RepelCtx(
    xs: cast[ptr UncheckedArray[float32]](addr xs[0]),
    ys: cast[ptr UncheckedArray[float32]](addr ys[0]),
    fx: cast[ptr UncheckedArray[float32]](addr fx[0]),
    fy: cast[ptr UncheckedArray[float32]](addr fy[0]),
    ids: cast[ptr UncheckedArray[int64]](addr ids[0]),
    cxs: cast[ptr UncheckedArray[int]](addr cxs[0]),
    cys: cast[ptr UncheckedArray[int]](addr cys[0]),
    start: cast[ptr UncheckedArray[int32]](addr start[0]),
    items: cast[ptr UncheckedArray[int32]](addr items[0]),
    mask: buckets - 1)
  for iteration in 0 ..< iterations:
    let temp = startTemp * (1.0'f32 - iteration.float32 / iterations.float32) + 0.5'f32

    # Raster (Zellgroesse = Reichweite) als Counting Sort ueber gehashte Eimer;
    # innerhalb eines Eimers bleiben die Knoten nach Index sortiert.
    for bucket in 0 .. buckets: start[bucket] = 0
    for i in 0 ..< n:
      cxs[i] = floor(xs[i] / RepelRadius).int
      cys[i] = floor(ys[i] / RepelRadius).int
      inc start[cellBucket(cxs[i], cys[i], buckets - 1) + 1]
    for bucket in 0 ..< buckets: start[bucket + 1] += start[bucket]
    var fill = start  # Schreibposition je Eimer
    for i in 0 ..< n:
      let bucket = cellBucket(cxs[i], cys[i], buckets - 1)
      items[fill[bucket]] = i.int32
      inc fill[bucket]

    # Schwerkraft + Abstossung (parallel, je Knoten unabhaengig)
    parallelFor(n, 256, repelChunk, addr ctx)

    # Federn entlang der Kanten
    for edge in graph.edges:
      let fromNode = edge.a
      let bucket = edge.b
      let dx = xs[bucket] - xs[fromNode]
      let dy = ys[bucket] - ys[fromNode]
      let distance = max(sqrt(dx * dx + dy * dy), 0.01'f32)
      # Widerspruch: Faeden weiter auseinander, das Netz verzweigt sich sichtbar
      let contradict = edge.kind == ekContradicts
      let rest = RestLength * (1.6'f32 - edge.weight) * (if contradict: 1.9'f32 else: 1.0'f32)
      let force = SpringForce * (distance - rest) * (0.5'f32 + edge.weight) * (if contradict: 0.6'f32 else: 1.0'f32)
      fx[fromNode] += dx / distance * force
      fy[fromNode] += dy / distance * force
      fx[bucket] -= dx / distance * force
      fy[bucket] -= dy / distance * force

    # Cluster-Sog (verdichtet Fruchtkoerper): Schwerpunkte aus den aktuellen Positionen
    for clusterIndex, cluster in graph.clusters:
      var sx, sy = 0.0'f32
      for member in cluster.members:
        sx += xs[member]
        sy += ys[member]
      let k = max(cluster.members.len, 1).float32
      ccx[clusterIndex] = sx / k
      ccy[clusterIndex] = sy / k
    for clusterIndex, cluster in graph.clusters:
      for member in cluster.members:
        fx[member] += (ccx[clusterIndex] - xs[member]) * ClusterPull
        fy[member] += (ccy[clusterIndex] - ys[member]) * ClusterPull

    for i in 0 ..< n:
      let mag = sqrt(fx[i] * fx[i] + fy[i] * fy[i])
      if mag < 1e-6'f32 or (frozen.len > 0 and frozen[i]): continue
      let step = min(mag, temp)
      xs[i] += fx[i] / mag * step
      ys[i] += fy[i] / mag * step
  for i in 0 ..< n:
    graph.nodes[i].x = xs[i]
    graph.nodes[i].y = ys[i]
  updateCentroids(graph)

proc positions*(graph: Graph): PosMap =
  ## Extrahiert die Positionen fuer den naechsten Snapshot.
  for n in graph.nodes: result[n.id] = (x: n.x, y: n.y)

proc layoutGraph*(graph: var Graph, prev: PosMap, iterations: int,
    startTemp = 14.0'f32, freezeKnown = false) =
  ## Komplettes Layout: Startpositionen setzen und relaxieren. Mit `freezeKnown`
  ## bleiben Knoten aus `prev` exakt an ihrem Platz, nur neue Knoten finden ihren.
  seedPositions(graph, prev)
  var frozen: seq[bool]
  if freezeKnown:
    frozen = newSeq[bool](graph.nodes.len)
    for i, n in graph.nodes: frozen[i] = n.id in prev
  relax(graph, iterations, startTemp, frozen)

proc markSprouts*(graph: var Graph, known: PosMap) =
  ## Markiert Knoten, die im vorigen Snapshot fehlten, als sprossend: sie starten
  ## am staerksten bereits bekannten Nachbarn (dem naechsten Faden) und wachsen
  ## von dort an ihren Platz. Ohne `known` (erster Snapshot) bleibt alles ausgewachsen.
  if known.len == 0: return
  var bestW = newSeq[float32](graph.nodes.len)
  for i in 0 ..< bestW.len: bestW[i] = -1.0'f32
  for i in 0 ..< graph.nodes.len:
    graph.nodes[i].originX = graph.nodes[i].x
    graph.nodes[i].originY = graph.nodes[i].y
    if graph.nodes[i].id notin known: graph.nodes[i].sprout = 0.0'f32
  for edge in graph.edges:
    for (n, o) in [(edge.a, edge.b), (edge.b, edge.a)]:
      if graph.nodes[n].sprout < 1.0'f32 and graph.nodes[o].id in known and edge.weight > bestW[n]:
        bestW[n] = edge.weight
        graph.nodes[n].originX = graph.nodes[o].x
        graph.nodes[n].originY = graph.nodes[o].y
