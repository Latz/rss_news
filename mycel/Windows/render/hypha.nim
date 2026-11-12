## Faeden: Kanten gleicher Staerke und gleichen Verrottungsgrads bilden EINE
## Pfadgeometrie, die nur beim Snapshot-Wechsel gebaut und pro Frame mit einem
## Draw-Call gezeichnet wird. Verrottende Faeden sind duenner, braeunlich und
## zerfasert (unterbrochene, verrauschte Teilstuecke); Kanten zu sprossenden
## Knoten liegen in einer eigenen Geometrie und blenden mit der Spross-Animation ein.
import std/[algorithm, math]
import ../[anim, graph, scene]
when defined(windows): import ../win32/[com, d2d]
else: import qt/[com, d2d]   # Wayland: ../../Wayland/src/qt (QPainter)

const GeomCount = 12  # 3 Staerken x 3 Verrottungsstufen + Spross + CONFIRMS + CONTRADICTS

type
  Hyphae* = object
    geoms: array[GeomCount, Com]
    version*: int   ## steigt bei jedem Neuaufbau (Cache-Invalidierung)

  HyphaCache* = object
    ## Gerasterte Faden-Ebene: wird nur bei geaenderter Kamera, Groesse oder
    ## Geometrie neu gezeichnet, sonst genuegt ein Blit (der Software-Renderer
    ## braucht fuer tausende Faeden sonst ~15 ms je Frame).
    bitmap: Com
    zoom, offX, offY, sprout: float32
    w, h, epoch, version: int

var hyphaVersion = 0

const
  SproutGeom = 9
  ConfirmGeom = 10
  ContradictGeom = 11
  ConfirmColor = (r: 0.96'f32, g: 0.74'f32, b: 0.34'f32)      # waermer
  ContradictColor = (r: 0.74'f32, g: 0.50'f32, b: 0.80'f32)   # kuehl, leicht roetlich
  ContradictKink = 0.22'f32   # seitlicher Knick der Widerspruchs-Faeden
  LodWeakBelow = 1.3'f32      # unter diesem Zoom entfallen die schwaechsten Faeden
  LodMediumBelow = 0.6'f32    # unter diesem Zoom auch die mittleren
  Widths = [0.7'f32, 1.2'f32, 2.2'f32]
  Alphas = [0.16'f32, 0.30'f32, 0.55'f32]
  Bend = 0.14'f32
  FrayPieces = 6
  AliveColor = (r: 0.80'f32, g: 0.72'f32, b: 0.56'f32)
  FadingColor = (r: 0.68'f32, g: 0.58'f32, b: 0.42'f32)
  RottingColor = (r: 0.46'f32, g: 0.32'f32, b: 0.21'f32)
  RotAlpha = [1.0'f32, 0.75'f32, 0.45'f32]
  RotWidth = [1.0'f32, 0.9'f32, 0.65'f32]
  CompostedAt = 0.85'f32   ## ab hier werden Faeden nicht mehr gezeichnet

func weightBucket(weight, q40, q75: float32): int =
  ## Staerkestufe nach Rang im aktuellen Graphen (schwaechste 40 % / mittlere / staerkste 25 %).
  if weight >= q75: 2 elif weight >= q40: 1 else: 0

func rotBucket(rot: float32): int =
  if rot < 0.05'f32: 0 elif rot < 0.45'f32: 1 else: 2

func bezierAt(startValue, control1, control2, endValue, progress: float32): float32 =
  let remaining = 1.0'f32 - progress
  remaining * remaining * remaining * startValue + 3 * remaining * remaining * progress * control1 + 3 * remaining * progress * progress * control2 + progress * progress * progress * endValue

proc addFrayed(path: PathBuilder, ax, ay, c1x, c1y, c2x, c2y, endX, endY: float32,
    seed: int64, len: float32) =
  ## Zerfaserte Variante: Teilstuecke mit Luecken und seitlichem Rauschen.
  for k in 0 ..< FrayPieces:
    let random = hash01(seed + k * 7919)
    if random < 0.28'f32: continue  # Luecke
    let t0 = k.float32 / FrayPieces.float32 + 0.02'f32
    let t1 = (k + 1).float32 / FrayPieces.float32 - 0.02'f32
    let jitter = (hash01(seed * 31 + k) - 0.5'f32) * len * 0.05'f32
    let x0 = bezierAt(ax, c1x, c2x, endX, t0)
    let y0 = bezierAt(ay, c1y, c2y, endY, t0)
    let x1 = bezierAt(ax, c1x, c2x, endX, t1) + jitter
    let y1 = bezierAt(ay, c1y, c2y, endY, t1) - jitter
    let midX = (x0 + x1) / 2 + jitter * 1.5'f32
    let midY = (y0 + y1) / 2 - jitter * 1.5'f32
    path.beginFigure(x0, y0)
    path.bezierTo(midX, midY, midX, midY, x1, y1)
    path.endFigure()

proc buildHyphae*(gfx: Gfx, graph: Graph): Hyphae =
  ## Erzeugt die Faden-Geometrien (leicht gekruemmte Beziers).
  var weights: seq[float32]
  for edge in graph.edges: weights.add edge.weight
  weights.sort()
  let q40 = if weights.len > 0: weights[weights.len * 40 div 100] else: 0'f32
  let q75 = if weights.len > 0: weights[weights.len * 75 div 100] else: 0'f32
  var paths: array[GeomCount, PathBuilder]
  for i in 0 ..< GeomCount: paths[i] = newPath(gfx)
  for edge in graph.edges:
    let nodeA = graph.nodes[edge.a]
    let nodeB = graph.nodes[edge.b]
    let dx = nodeB.x - nodeA.x
    let dy = nodeB.y - nodeA.y
    let len = sqrt(dx * dx + dy * dy)
    if len < 0.5'f32: continue
    let rot = max(nodeA.rot, nodeB.rot)
    let sprouting = nodeA.sprout < 1.0'f32 or nodeB.sprout < 1.0'f32
    if rot >= CompostedAt and not sprouting: continue
    let side = if hash01(nodeA.id xor (nodeB.id shl 1)) < 0.5'f32: -1.0'f32 else: 1.0'f32
    let off = len * Bend * side
    let normalX = -dy / len * off
    let normalY = dx / len * off
    let c1x = nodeA.x + dx * 0.33'f32 + normalX
    let c1y = nodeA.y + dy * 0.33'f32 + normalY
    let c2x = nodeA.x + dx * 0.66'f32 + normalX
    let c2y = nodeA.y + dy * 0.66'f32 + normalY
    let bucketIndex = rotBucket(rot)
    # CONFIRMS/CONTRADICTS bleiben farbig, solange das Thema nicht verrottet
    let special = edge.kind in {ekConfirms, ekContradicts} and bucketIndex < 2 and not sprouting
    let idx =
      if sprouting: SproutGeom
      elif special: (if edge.kind == ekConfirms: ConfirmGeom else: ContradictGeom)
      else: weightBucket(edge.weight, q40, q75) * 3 + bucketIndex
    if special and edge.kind == ekContradicts:
      # sichtbarer Knick: zwei fast gerade Teilstuecke ueber einen seitlich versetzten Punkt
      let kinkX = (nodeA.x + nodeB.x) / 2 + normalX * ContradictKink / Bend
      let kinkY = (nodeA.y + nodeB.y) / 2 + normalY * ContradictKink / Bend
      paths[idx].beginFigure(nodeA.x, nodeA.y)
      paths[idx].bezierTo(nodeA.x, nodeA.y, kinkX, kinkY, kinkX, kinkY)
      paths[idx].bezierTo(kinkX, kinkY, nodeB.x, nodeB.y, nodeB.x, nodeB.y)
      paths[idx].endFigure()
    elif bucketIndex == 2 and not sprouting:
      addFrayed(paths[idx], nodeA.x, nodeA.y, c1x, c1y, c2x, c2y, nodeB.x, nodeB.y, nodeA.id xor nodeB.id, len)
    else:
      paths[idx].beginFigure(nodeA.x, nodeA.y)
      paths[idx].bezierTo(c1x, c1y, c2x, c2y, nodeB.x, nodeB.y)
      paths[idx].endFigure()
  for i in 0 ..< GeomCount:
    result.geoms[i] = paths[i].finish()
  inc hyphaVersion
  result.version = hyphaVersion

proc destroy*(h: var Hyphae) =
  for i in 0 ..< GeomCount: comRelease(h.geoms[i])

proc draw*(h: Hyphae, gfx: Gfx, zoom, sproutProgress: float32) =
  ## Zeichnet die Faeden (Welt-Transform gesetzt); Mindestbreite 1 px.
  # Detailstufe (LOD): bei kleinem Zoom nur die staerksten Faeden zeichnen
  let firstBucket = if zoom < LodMediumBelow: 2 elif zoom < LodWeakBelow: 1 else: 0
  for bucket in firstBucket ..< 3:
    for rotBucket in 0 ..< 3:
      let geom = h.geoms[bucket * 3 + rotBucket]
      if geom.isNil: continue
      let color = [AliveColor, FadingColor, RottingColor][rotBucket]
      gfx.setColor(rgba(color.r, color.g, color.b, Alphas[bucket] * RotAlpha[rotBucket]))
      gfx.drawGeometry(geom, max(Widths[bucket] * RotWidth[rotBucket], 1.0'f32 / zoom))
  if not h.geoms[ConfirmGeom].isNil:
    gfx.setColor(rgba(ConfirmColor.r, ConfirmColor.g, ConfirmColor.b, 0.55'f32))
    gfx.drawGeometry(h.geoms[ConfirmGeom], max(1.8'f32, 1.0'f32 / zoom))
  if not h.geoms[ContradictGeom].isNil:
    gfx.setColor(rgba(ContradictColor.r, ContradictColor.g, ContradictColor.b, 0.62'f32))
    gfx.drawGeometry(h.geoms[ContradictGeom], max(1.6'f32, 1.0'f32 / zoom))
  if not h.geoms[SproutGeom].isNil and sproutProgress > 0:
    gfx.setColor(rgba(AliveColor.r, AliveColor.g, AliveColor.b,
      0.5'f32 * easeOutCubic(sproutProgress)))
    gfx.drawGeometry(h.geoms[SproutGeom], max(Widths[1], 1.0'f32 / zoom))

proc updateCache*(cache: var HyphaCache, h: Hyphae, gfx: Gfx, cam: Camera,
    sproutProgress: float32) =
  ## Zeichnet die Faden-Ebene neu in die Offscreen-Bitmap, falls sie veraltet ist.
  ## Muss VOR `gfx.beginDraw()` des Haupt-Frames aufgerufen werden.
  let sizeChanged = cache.w != gfx.widthPx or cache.h != gfx.heightPx or cache.epoch != gfx.epoch
  let stale = cache.bitmap.isNil or sizeChanged or cache.version != h.version or
    cache.zoom != cam.zoom or cache.offX != cam.offsetX or cache.offY != cam.offsetY or
    cache.sprout != sproutProgress
  if not stale: return
  if cache.bitmap.isNil or sizeChanged:
    comRelease(cache.bitmap)
    cache.bitmap = gfx.createOffscreen()
  gfx.beginOffscreen(cache.bitmap)
  gfx.clear(rgba(0, 0, 0, 0))
  gfx.setTransform(Matrix3x2(m11: cam.zoom, m22: cam.zoom, dx: cam.offsetX, dy: cam.offsetY))
  h.draw(gfx, cam.zoom, sproutProgress)
  let endResult = gfx.endOffscreen()
  cache.w = gfx.widthPx
  cache.h = gfx.heightPx
  cache.epoch = gfx.epoch
  cache.version = h.version
  cache.zoom = cam.zoom
  cache.offX = cam.offsetX
  cache.offY = cam.offsetY
  cache.sprout = sproutProgress
  if endResult == RecreateTarget:
    cache.version = -1  # naechster Frame: neu zeichnen (Geraet wird im Haupt-Frame neu aufgebaut)

proc drawCached*(cache: HyphaCache, gfx: Gfx) =
  ## Blittet die gecachte Faden-Ebene (Identitaets-Transform wird gesetzt).
  if cache.bitmap.isNil: return
  gfx.setTransform(IdentityMatrix)
  gfx.drawOffscreen(cache.bitmap)

proc destroy*(cache: var HyphaCache) =
  comRelease(cache.bitmap)

proc drawFocusEdges*(gfx: Gfx, graph: Graph, focus: int, zoom: float32) =
  ## Zeichnet die Faeden des fokussierten Knotens hell ueber der Abdunklung
  ## (Welt-Transform gesetzt); gleiche Kruemmung wie in `buildHyphae`.
  var path = gfx.newPath()
  var any = false
  for edge in graph.edges:
    if edge.a != focus.int32 and edge.b != focus.int32: continue
    let nodeA = graph.nodes[edge.a]
    let nodeB = graph.nodes[edge.b]
    let dx = nodeB.x - nodeA.x
    let dy = nodeB.y - nodeA.y
    let len = sqrt(dx * dx + dy * dy)
    if len < 0.5'f32: continue
    let side = if hash01(nodeA.id xor (nodeB.id shl 1)) < 0.5'f32: -1.0'f32 else: 1.0'f32
    let normalX = -dy / len * len * Bend * side
    let normalY = dx / len * len * Bend * side
    path.beginFigure(nodeA.x, nodeA.y)
    path.bezierTo(nodeA.x + dx * 0.33'f32 + normalX, nodeA.y + dy * 0.33'f32 + normalY,
      nodeA.x + dx * 0.66'f32 + normalX, nodeA.y + dy * 0.66'f32 + normalY, nodeB.x, nodeB.y)
    path.endFigure()
    any = true
  var geo = path.finish()
  if any:
    gfx.setColor(rgba(0.98, 0.92, 0.70, 0.85))
    gfx.drawGeometry(geo, max(1.6'f32, 1.5'f32 / zoom))
  comRelease(geo)
