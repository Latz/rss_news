## Faeden: Kanten gleicher Staerke und gleichen Verrottungsgrads bilden EINE
## Pfadgeometrie, die nur beim Snapshot-Wechsel gebaut und pro Frame mit einem
## Draw-Call gezeichnet wird. Verrottende Faeden sind duenner, braeunlich und
## zerfasert (unterbrochene, verrauschte Teilstuecke); Kanten zu sprossenden
## Knoten liegen in einer eigenen Geometrie und blenden mit der Spross-Animation ein.
import std/[algorithm, math]
import ../[anim, graph, scene]
import ../win32/[com, d2d]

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

func bezierAt(a, c1, c2, b, t: float32): float32 =
  let u = 1.0'f32 - t
  u * u * u * a + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * b

proc addFrayed(p: PathBuilder, ax, ay, c1x, c1y, c2x, c2y, bx, by: float32,
    seed: int64, len: float32) =
  ## Zerfaserte Variante: Teilstuecke mit Luecken und seitlichem Rauschen.
  for k in 0 ..< FrayPieces:
    let r = hash01(seed + k * 7919)
    if r < 0.28'f32: continue  # Luecke
    let t0 = k.float32 / FrayPieces.float32 + 0.02'f32
    let t1 = (k + 1).float32 / FrayPieces.float32 - 0.02'f32
    let jitter = (hash01(seed * 31 + k) - 0.5'f32) * len * 0.05'f32
    let x0 = bezierAt(ax, c1x, c2x, bx, t0)
    let y0 = bezierAt(ay, c1y, c2y, by, t0)
    let x1 = bezierAt(ax, c1x, c2x, bx, t1) + jitter
    let y1 = bezierAt(ay, c1y, c2y, by, t1) - jitter
    let xm = (x0 + x1) / 2 + jitter * 1.5'f32
    let ym = (y0 + y1) / 2 - jitter * 1.5'f32
    p.beginFigure(x0, y0)
    p.bezierTo(xm, ym, xm, ym, x1, y1)
    p.endFigure()

proc buildHyphae*(gfx: Gfx, g: Graph): Hyphae =
  ## Erzeugt die Faden-Geometrien (leicht gekruemmte Beziers).
  var ws: seq[float32]
  for e in g.edges: ws.add e.weight
  ws.sort()
  let q40 = if ws.len > 0: ws[ws.len * 40 div 100] else: 0'f32
  let q75 = if ws.len > 0: ws[ws.len * 75 div 100] else: 0'f32
  var paths: array[GeomCount, PathBuilder]
  for i in 0 ..< GeomCount: paths[i] = newPath(gfx)
  for e in g.edges:
    let a = g.nodes[e.a]
    let b = g.nodes[e.b]
    let dx = b.x - a.x
    let dy = b.y - a.y
    let len = sqrt(dx * dx + dy * dy)
    if len < 0.5'f32: continue
    let rot = max(a.rot, b.rot)
    let sprouting = a.sprout < 1.0'f32 or b.sprout < 1.0'f32
    if rot >= CompostedAt and not sprouting: continue
    let side = if hash01(a.id xor (b.id shl 1)) < 0.5'f32: -1.0'f32 else: 1.0'f32
    let off = len * Bend * side
    let nx = -dy / len * off
    let ny = dx / len * off
    let c1x = a.x + dx * 0.33'f32 + nx
    let c1y = a.y + dy * 0.33'f32 + ny
    let c2x = a.x + dx * 0.66'f32 + nx
    let c2y = a.y + dy * 0.66'f32 + ny
    let rb = rotBucket(rot)
    # CONFIRMS/CONTRADICTS bleiben farbig, solange das Thema nicht verrottet
    let special = e.kind in {ekConfirms, ekContradicts} and rb < 2 and not sprouting
    let idx =
      if sprouting: SproutGeom
      elif special: (if e.kind == ekConfirms: ConfirmGeom else: ContradictGeom)
      else: weightBucket(e.weight, q40, q75) * 3 + rb
    if special and e.kind == ekContradicts:
      # sichtbarer Knick: zwei fast gerade Teilstuecke ueber einen seitlich versetzten Punkt
      let kx = (a.x + b.x) / 2 + nx * ContradictKink / Bend
      let ky = (a.y + b.y) / 2 + ny * ContradictKink / Bend
      paths[idx].beginFigure(a.x, a.y)
      paths[idx].bezierTo(a.x, a.y, kx, ky, kx, ky)
      paths[idx].bezierTo(kx, ky, b.x, b.y, b.x, b.y)
      paths[idx].endFigure()
    elif rb == 2 and not sprouting:
      addFrayed(paths[idx], a.x, a.y, c1x, c1y, c2x, c2y, b.x, b.y, a.id xor b.id, len)
    else:
      paths[idx].beginFigure(a.x, a.y)
      paths[idx].bezierTo(c1x, c1y, c2x, c2y, b.x, b.y)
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
  for wb in firstBucket ..< 3:
    for rb in 0 ..< 3:
      let geom = h.geoms[wb * 3 + rb]
      if geom.isNil: continue
      let c = [AliveColor, FadingColor, RottingColor][rb]
      gfx.setColor(rgba(c.r, c.g, c.b, Alphas[wb] * RotAlpha[rb]))
      gfx.drawGeometry(geom, max(Widths[wb] * RotWidth[rb], 1.0'f32 / zoom))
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

proc updateCache*(c: var HyphaCache, h: Hyphae, gfx: Gfx, cam: Camera,
    sproutProgress: float32) =
  ## Zeichnet die Faden-Ebene neu in die Offscreen-Bitmap, falls sie veraltet ist.
  ## Muss VOR `gfx.beginDraw()` des Haupt-Frames aufgerufen werden.
  let sizeChanged = c.w != gfx.widthPx or c.h != gfx.heightPx or c.epoch != gfx.epoch
  let stale = c.bitmap.isNil or sizeChanged or c.version != h.version or
    c.zoom != cam.zoom or c.offX != cam.offsetX or c.offY != cam.offsetY or
    c.sprout != sproutProgress
  if not stale: return
  if c.bitmap.isNil or sizeChanged:
    comRelease(c.bitmap)
    c.bitmap = gfx.createOffscreen()
  gfx.beginOffscreen(c.bitmap)
  gfx.clear(rgba(0, 0, 0, 0))
  gfx.setTransform(Matrix3x2(m11: cam.zoom, m22: cam.zoom, dx: cam.offsetX, dy: cam.offsetY))
  h.draw(gfx, cam.zoom, sproutProgress)
  let hr = gfx.endOffscreen()
  c.w = gfx.widthPx
  c.h = gfx.heightPx
  c.epoch = gfx.epoch
  c.version = h.version
  c.zoom = cam.zoom
  c.offX = cam.offsetX
  c.offY = cam.offsetY
  c.sprout = sproutProgress
  if hr == RecreateTarget:
    c.version = -1  # naechster Frame: neu zeichnen (Geraet wird im Haupt-Frame neu aufgebaut)

proc drawCached*(c: HyphaCache, gfx: Gfx) =
  ## Blittet die gecachte Faden-Ebene (Identitaets-Transform wird gesetzt).
  if c.bitmap.isNil: return
  gfx.setTransform(IdentityMatrix)
  gfx.drawOffscreen(c.bitmap)

proc destroy*(c: var HyphaCache) =
  comRelease(c.bitmap)

proc drawFocusEdges*(gfx: Gfx, g: Graph, focus: int, zoom: float32) =
  ## Zeichnet die Faeden des fokussierten Knotens hell ueber der Abdunklung
  ## (Welt-Transform gesetzt); gleiche Kruemmung wie in `buildHyphae`.
  var path = gfx.newPath()
  var any = false
  for e in g.edges:
    if e.a != focus.int32 and e.b != focus.int32: continue
    let a = g.nodes[e.a]
    let b = g.nodes[e.b]
    let dx = b.x - a.x
    let dy = b.y - a.y
    let len = sqrt(dx * dx + dy * dy)
    if len < 0.5'f32: continue
    let side = if hash01(a.id xor (b.id shl 1)) < 0.5'f32: -1.0'f32 else: 1.0'f32
    let nx = -dy / len * len * Bend * side
    let ny = dx / len * len * Bend * side
    path.beginFigure(a.x, a.y)
    path.bezierTo(a.x + dx * 0.33'f32 + nx, a.y + dy * 0.33'f32 + ny,
      a.x + dx * 0.66'f32 + nx, a.y + dy * 0.66'f32 + ny, b.x, b.y)
    path.endFigure()
    any = true
  var geo = path.finish()
  if any:
    gfx.setColor(rgba(0.98, 0.92, 0.70, 0.85))
    gfx.drawGeometry(geo, max(1.6'f32, 1.5'f32 / zoom))
  comRelease(geo)
