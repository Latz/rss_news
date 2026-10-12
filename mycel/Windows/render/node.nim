## Artikel-Knoten und Headline-Labels (DirectWrite, gecachte Layouts, LOD).
import std/tables
import ../[anim, graph]
import ../scene
import ../win32/[com, d2d, dwrite]

type
  LabelCache* = ref object
    ## Gecachte `IDWriteTextLayout`s je Artikel (statt Neuaufbau pro Frame).
    layouts: Table[int64, Com]

  LabelFonts* = object
    node*, fruit*: Com   ## Textformate (Knoten- und Fruchtkoerper-Labels)

const
  NodeLabelMinZoom = 1.0'f32    ## Knoten-Labels erst ab diesem Zoom
  FruitLabelMinZoom = 0.35'f32  ## Fruchtkoerper-Labels ab diesem Zoom
  MaxLabelsPerFrame = 120
  HaloPx = 1.2'f32  ## Versatz des dunklen Textrands in Pixeln
  MaxNewLayoutsPerFrame = 24
  MaxCachedLayouts = 600
  MaxLabelChars = 52
  LabelWidth = 230.0'f32
  LabelHeight = 40.0'f32
  NodeRadius = 3.2'f32
  Unclustered = rgba(0.78, 0.70, 0.55)

proc newLabelCache*(): LabelCache = LabelCache()

proc clear*(c: LabelCache) =
  ## Gibt alle gecachten Layouts frei.
  for _, l in c.layouts.mpairs:
    var layout = l
    comRelease(layout)
  c.layouts.clear()

func shorten(s: string): string =
  ## Kuerzt auf `MaxLabelChars` Zeichen (UTF-8-sicher an Zeichengrenzen).
  if s.len <= MaxLabelChars: return s
  var cut = MaxLabelChars
  while cut > 0 and (s[cut].ord and 0xC0) == 0x80: dec cut
  s[0 ..< cut] & "…"

proc drawNodes*(gfx: Gfx, g: Graph, cam: Camera, viewW, viewH: float32,
    selected: int): int =
  ## Zeichnet sichtbare Knoten (Welt-Transform gesetzt); liefert die Anzahl.
  ## Verrottung faerbt braun und blendet aus (Kompost = kaum sichtbare Spore),
  ## Aufmerksamkeit macht Knoten groesser, Sprossen wachsen mit Ueberschwingen.
  ## Performance: Cluster werden gruppiert gezeichnet und die Brush-Farbe nur bei
  ## Aenderung gesetzt (SetColor ist der teuerste Aufruf je Knoten).
  let brown = hsv(0.07'f32, 0.45'f32, 0.42'f32)
  var lastCol = ColorF(r: -1)
  var count = 0

  proc drawOne(i: int) =
    let n = g.nodes[i]
    let (x, y) = n.shownPos
    if not cam.visibleAt(x, y, NodeRadius * 2, viewW, viewH): return
    inc count
    let rot = n.rotShown
    var base = Unclustered
    if n.cluster >= 0:
      base = hsv(g.clusters[n.cluster].clusterHue, 0.45'f32, 0.95'f32)
    let col = ColorF(r: lerp(base.r, brown.r, rot), g: lerp(base.g, brown.g, rot),
      b: lerp(base.b, brown.b, rot), a: 0.9'f32 * (1.0'f32 - 0.88'f32 * rot))
    let grow = if n.sprout < 1.0'f32: max(easeOutBack(n.sprout), 0.0'f32) else: 1.0'f32
    let radius = NodeRadius * (1.0'f32 + 0.12'f32 * min(n.attention, 5.0'f32)) *
      (1.0'f32 - 0.55'f32 * rot) * grow
    if i == selected:
      gfx.setColor(rgba(1.0, 0.95, 0.75, 0.35))
      gfx.fillEllipse(x, y, radius * 3.2'f32, radius * 3.2'f32)
      lastCol = ColorF(r: -1)
    if col != lastCol:
      gfx.setColor(col)
      lastCol = col
    gfx.fillEllipse(x, y, radius, radius)

  for c in g.clusters:
    for m in c.members: drawOne(m)
  for i, n in g.nodes:
    if n.cluster < 0: drawOne(i)
  count

proc drawLabels*(gfx: Gfx, dw: DWrite, fonts: LabelFonts, cache: LabelCache,
    g: Graph, cam: Camera, viewW, viewH: float32) =
  ## Zeichnet Headline-Labels im Bildschirmraum (konstante Schriftgroesse), mit
  ## Zoom-LOD und einfacher Ueberlappungsvermeidung. Transform wird zurueckgesetzt.
  if cache.layouts.len > MaxCachedLayouts: cache.clear()
  gfx.setTransform(IdentityMatrix)
  var taken: seq[RectF]
  var drawn, created = 0

  proc overlaps(r: RectF): bool =
    for t in taken:
      if r.left < t.right and r.right > t.left and r.top < t.bottom and r.bottom > t.top:
        return true

  proc place(id: int64, text: string, fmt: Com, sx, sy: float32, color: ColorF) =
    if drawn >= MaxLabelsPerFrame: return
    let rect = RectF(left: sx, top: sy, right: sx + LabelWidth, bottom: sy + 30)
    if rect.right < 0 or rect.left > viewW or rect.bottom < 0 or rect.top > viewH: return
    if overlaps(RectF(left: rect.left, top: rect.top,
        right: rect.left + min(LabelWidth, text.len.float32 * 6.5'f32), bottom: rect.bottom)):
      return
    var layout = cache.layouts.getOrDefault(id)
    if layout.isNil:
      if created >= MaxNewLayoutsPerFrame: return
      layout = dw.textLayout(shorten(text), fmt, LabelWidth, LabelHeight)
      cache.layouts[id] = layout
      inc created
    taken.add RectF(left: rect.left, top: rect.top,
      right: rect.left + min(LabelWidth, text.len.float32 * 6.5'f32), bottom: rect.bottom)
    # Dunkler Rand: das helle Label bleibt auch ueber hellem Glow oder Faeden lesbar.
    gfx.setColor(rgba(0.03, 0.04, 0.02, min(0.9'f32, color.a * 0.95'f32)))
    for (dx, dy) in [(-HaloPx, 0.0'f32), (HaloPx, 0.0'f32), (0.0'f32, -HaloPx), (0.0'f32, HaloPx)]:
      gfx.drawLayout(sx + dx, sy + dy, layout)
    gfx.setColor(color)
    gfx.drawLayout(sx, sy, layout)
    inc drawn

  if cam.zoom >= FruitLabelMinZoom:
    for c in g.clusters:
      if not c.isFruit or c.rot >= 0.85'f32: continue
      let (sx, sy) = cam.worldToScreen(c.cx, c.cy)
      let n = g.nodes[c.newest]
      place(-n.id - 1, n.title, fonts.fruit, sx + c.fruitRadius * cam.zoom * 0.7'f32,
        sy - 8, hsv(c.clusterHue, 0.25'f32, 1.0'f32, 0.95'f32 * (1.0'f32 - 0.8'f32 * c.rot)))
  if cam.zoom >= NodeLabelMinZoom:
    # Beschriftung nur fuer verbundene Knoten (mit Faden oder in einem Cluster);
    # Einzelartikel bleiben stumme Punkte (Titel erscheint beim Ueberfahren/Auswaehlen)
    var connected = newSeq[bool](g.nodes.len)
    for e in g.edges:
      connected[e.a] = true
      connected[e.b] = true
    for i, n in g.nodes:
      if not (connected[i] or n.cluster >= 0): continue
      if n.rotShown >= 0.85'f32 or n.sprout < 1.0'f32: continue
      let (px, py) = n.shownPos
      if not cam.visibleAt(px, py, NodeRadius, viewW, viewH): continue
      let (sx, sy) = cam.worldToScreen(px, py)
      place(n.id, n.title, fonts.node, sx + 7, sy - 7,
        rgba(0.86, 0.82, 0.70, 0.85 * (1.0'f32 - 0.8'f32 * n.rotShown)))
