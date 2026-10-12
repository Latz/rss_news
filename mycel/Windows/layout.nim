## Growth-Layout: neue Knoten wachsen von innen nach aussen, danach kraftbasierte
## Feinabstimmung (Abstossung per Raster, Federn entlang der Kanten, Cluster-Sog).
## Rein und deterministisch; Positionen bekannter Knoten bleiben stabil.
import std/[math, tables]
import graph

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


proc seedPositions*(g: var Graph, prev: PosMap) =
  ## Setzt Startpositionen: bekannte Knoten behalten ihren Platz, neue wachsen
  ## aus ihrem staerksten bereits platzierten Nachbarn; Waise auf einer Spirale
  ## (aeltere innen, juengere aussen).
  var placed = newSeq[bool](g.nodes.len)
  for i, n in g.nodes:
    if n.id in prev:
      let p = prev[n.id]
      g.nodes[i].x = p.x
      g.nodes[i].y = p.y
      placed[i] = true
  var rank = 0
  for i in 0 ..< g.nodes.len:
    if placed[i]: continue
    # bester platzierter Nachbar
    var bw = -1.0'f32
    var bn = -1
    for e in g.edges:
      let other = if e.a == i.int32: e.b elif e.b == i.int32: e.a else: -1'i32
      if other >= 0 and placed[other] and e.weight > bw:
        bw = e.weight
        bn = other
    let ang = hash01(g.nodes[i].id) * 2 * PI.float32
    if bn >= 0:
      let r = RestLength * (1.6'f32 - bw) * 0.8'f32
      g.nodes[i].x = g.nodes[bn].x + cos(ang) * r
      g.nodes[i].y = g.nodes[bn].y + sin(ang) * r
    else:
      let r = RingStep * sqrt(float32(rank + 1))
      g.nodes[i].x = cos(GoldenAngle * rank.float32) * r
      g.nodes[i].y = sin(GoldenAngle * rank.float32) * r
      inc rank
    placed[i] = true

proc updateCentroids*(g: var Graph) =
  ## Berechnet die Cluster-Schwerpunkte aus den Knotenpositionen.
  for c in g.clusters.mitems:
    var sx, sy = 0.0'f32
    for m in c.members:
      sx += g.nodes[m].x
      sy += g.nodes[m].y
    let k = max(c.members.len, 1).float32
    c.cx = sx / k
    c.cy = sy / k

proc relax*(g: var Graph, iterations: int, startTemp = 14.0'f32, frozen: seq[bool] = @[]) =
  ## Fuehrt `iterations` Schritte der Kraftsimulation aus (abkuehlende Schrittweite).
  ## Knoten mit `frozen[i]` wirken auf andere, bewegen sich aber nicht.
  let n = g.nodes.len
  if n == 0: return
  var fx = newSeq[float32](n)
  var fy = newSeq[float32](n)
  for it in 0 ..< iterations:
    let temp = startTemp * (1.0'f32 - it.float32 / iterations.float32) + 0.5'f32
    for i in 0 ..< n:
      fx[i] = -g.nodes[i].x * Gravity
      fy[i] = -g.nodes[i].y * Gravity

    # Abstossung ueber Raster (Zellgroesse = Reichweite)
    var grid = initTable[(int, int), seq[int32]]()
    for i in 0 ..< n:
      let key = (floor(g.nodes[i].x / RepelRadius).int, floor(g.nodes[i].y / RepelRadius).int)
      grid.mgetOrPut(key, @[]).add i.int32
    for i in 0 ..< n:
      let cx = floor(g.nodes[i].x / RepelRadius).int
      let cy = floor(g.nodes[i].y / RepelRadius).int
      for gx in cx - 1 .. cx + 1:
        for gy in cy - 1 .. cy + 1:
          let cell = grid.getOrDefault((gx, gy))
          for j in cell:
            if j.int == i: continue
            var dx = g.nodes[i].x - g.nodes[j].x
            var dy = g.nodes[i].y - g.nodes[j].y
            var d2 = dx * dx + dy * dy
            if d2 >= RepelRadius * RepelRadius: continue
            if d2 < 0.01'f32:  # deckungsgleich: deterministisch trennen
              let a = hash01(g.nodes[i].id + g.nodes[j].id) * 2 * PI.float32
              dx = cos(a)
              dy = sin(a)
              d2 = 1.0'f32
            let d = sqrt(d2)
            let f = RepelForce * (1.0'f32 / d - 1.0'f32 / RepelRadius)
            fx[i] += dx / d * f
            fy[i] += dy / d * f

    # Federn entlang der Kanten
    for e in g.edges:
      let a = e.a
      let b = e.b
      let dx = g.nodes[b].x - g.nodes[a].x
      let dy = g.nodes[b].y - g.nodes[a].y
      let d = max(sqrt(dx * dx + dy * dy), 0.01'f32)
      # Widerspruch: Faeden weiter auseinander, das Netz verzweigt sich sichtbar
      let contradict = e.kind == ekContradicts
      let rest = RestLength * (1.6'f32 - e.weight) * (if contradict: 1.9'f32 else: 1.0'f32)
      let f = SpringForce * (d - rest) * (0.5'f32 + e.weight) * (if contradict: 0.6'f32 else: 1.0'f32)
      fx[a] += dx / d * f
      fy[a] += dy / d * f
      fx[b] -= dx / d * f
      fy[b] -= dy / d * f

    # Cluster-Sog (verdichtet Fruchtkoerper)
    updateCentroids(g)
    for c in g.clusters:
      for m in c.members:
        fx[m] += (c.cx - g.nodes[m].x) * ClusterPull
        fy[m] += (c.cy - g.nodes[m].y) * ClusterPull

    for i in 0 ..< n:
      let mag = sqrt(fx[i] * fx[i] + fy[i] * fy[i])
      if mag < 1e-6'f32 or (frozen.len > 0 and frozen[i]): continue
      let step = min(mag, temp)
      g.nodes[i].x += fx[i] / mag * step
      g.nodes[i].y += fy[i] / mag * step
  updateCentroids(g)

proc positions*(g: Graph): PosMap =
  ## Extrahiert die Positionen fuer den naechsten Snapshot.
  for n in g.nodes: result[n.id] = (x: n.x, y: n.y)

proc layoutGraph*(g: var Graph, prev: PosMap, iterations: int,
    startTemp = 14.0'f32, freezeKnown = false) =
  ## Komplettes Layout: Startpositionen setzen und relaxieren. Mit `freezeKnown`
  ## bleiben Knoten aus `prev` exakt an ihrem Platz, nur neue Knoten finden ihren.
  seedPositions(g, prev)
  var frozen: seq[bool]
  if freezeKnown:
    frozen = newSeq[bool](g.nodes.len)
    for i, n in g.nodes: frozen[i] = n.id in prev
  relax(g, iterations, startTemp, frozen)

proc markSprouts*(g: var Graph, known: PosMap) =
  ## Markiert Knoten, die im vorigen Snapshot fehlten, als sprossend: sie starten
  ## am staerksten bereits bekannten Nachbarn (dem naechsten Faden) und wachsen
  ## von dort an ihren Platz. Ohne `known` (erster Snapshot) bleibt alles ausgewachsen.
  if known.len == 0: return
  var bestW = newSeq[float32](g.nodes.len)
  for i in 0 ..< bestW.len: bestW[i] = -1.0'f32
  for i in 0 ..< g.nodes.len:
    g.nodes[i].originX = g.nodes[i].x
    g.nodes[i].originY = g.nodes[i].y
    if g.nodes[i].id notin known: g.nodes[i].sprout = 0.0'f32
  for e in g.edges:
    for (n, o) in [(e.a, e.b), (e.b, e.a)]:
      if g.nodes[n].sprout < 1.0'f32 and g.nodes[o].id in known and e.weight > bestW[n]:
        bestW[n] = e.weight
        g.nodes[n].originX = g.nodes[o].x
        g.nodes[n].originY = g.nodes[o].y
