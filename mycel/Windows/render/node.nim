## Artikel-Knoten und Headline-Labels (DirectWrite, gecachte Layouts, LOD).
import std/[algorithm, tables]
import ../[anim, graph]
import ../scene
when defined(windows): import ../win32/[com, d2d, dwrite]
else: import qt/[com, d2d, dwrite]   # Wayland: ../../Wayland/src/qt (QPainter)

type
  LabelCache* = ref object
    ## Gecachte `IDWriteTextLayout`s je Artikel (statt Neuaufbau pro Frame).
    layouts: Table[int64, Com]

  LabelFonts* = object
    node*, fruit*: Com   ## Textformate (Knoten- und Fruchtkoerper-Labels)

const
  NodeLabelMinZoom = 1.3'f32    ## Knoten-Labels erst ab diesem Zoom
  LabelPad = 4.0'f32            ## Abstand zwischen Labels / Polster der Textplatte
  FocusLabelMax = 8             ## Labels der staerksten Nachbarn des fokussierten Knotens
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

proc clear*(cache: LabelCache) =
  ## Gibt alle gecachten Layouts frei.
  for _, cachedLayout in cache.layouts.mpairs:
    var layout = cachedLayout
    comRelease(layout)
  cache.layouts.clear()

func shorten(text: string): string =
  ## Kuerzt auf `MaxLabelChars` Zeichen (UTF-8-sicher an Zeichengrenzen).
  if text.len <= MaxLabelChars: return text
  var cut = MaxLabelChars
  while cut > 0 and (text[cut].ord and 0xC0) == 0x80: dec cut
  text[0 ..< cut] & "…"

proc drawNodes*(gfx: Gfx, graph: Graph, cam: Camera, viewW, viewH: float32,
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
    let n = graph.nodes[i]
    let (x, y) = n.shownPos
    if not cam.visibleAt(x, y, NodeRadius * 2, viewW, viewH): return
    inc count
    let rot = n.rotShown
    var base = Unclustered
    if n.cluster >= 0:
      base = hsv(graph.clusters[n.cluster].clusterHue, 0.45'f32, 0.95'f32)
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

  for cluster in graph.clusters:
    for member in cluster.members: drawOne(member)
  for i, n in graph.nodes:
    if n.cluster < 0: drawOne(i)
  count

proc drawFocusNodes*(gfx: Gfx, graph: Graph, focus: int, neighbors: seq[int]) =
  ## Hebt den fokussierten Knoten und seine Nachbarn ueber der Abdunklung hervor
  ## (Welt-Transform gesetzt).
  for i in neighbors:
    let (x, y) = graph.nodes[i].shownPos
    gfx.setColor(rgba(1.0, 0.95, 0.78, 0.95))
    gfx.fillEllipse(x, y, NodeRadius * 1.15'f32, NodeRadius * 1.15'f32)
  let (fx, fy) = graph.nodes[focus].shownPos
  gfx.setColor(rgba(1.0, 0.95, 0.75, 0.30))
  gfx.fillEllipse(fx, fy, NodeRadius * 3.4'f32, NodeRadius * 3.4'f32)
  gfx.setColor(rgba(1.0, 0.98, 0.88, 1.0))
  gfx.fillEllipse(fx, fy, NodeRadius * 1.5'f32, NodeRadius * 1.5'f32)

proc drawLabels*(gfx: Gfx, dwrite: DWrite, fonts: LabelFonts, cache: LabelCache,
    g: Graph, cam: Camera, viewW, viewH: float32, focus: int = -1,
    neighbors: seq[int] = @[]) =
  ## Zeichnet Headline-Labels im Bildschirmraum (konstante Schriftgroesse).
  ## Reihenfolge nach Wichtigkeit (Fokus und Nachbarn, Cluster nach Groesse, dann
  ## Knoten nach Frische/Aufmerksamkeit); ein Label, das ein bereits gesetztes
  ## ueberdecken wuerde, entfaellt. Die Anzahl waechst mit dem Zoom: ganz heraus
  ## nur die Themen (Fruchtkoerper mit Artikelzahl), hinein dann die Einzeltitel.
  ## Dahinter liegt eine dunkle Platte fuer Lesbarkeit. Transform wird zurueckgesetzt.
  if cache.layouts.len > MaxCachedLayouts: cache.clear()
  gfx.setTransform(IdentityMatrix)
  var taken: seq[RectF]
  var created = 0

  proc overlaps(area: RectF): bool =
    for takenRect in taken:
      if area.left < takenRect.right and area.right > takenRect.left and area.top < takenRect.bottom and area.bottom > takenRect.top:
        return true

  proc place(id: int64, text: string, fmt: Com, sx, sy: float32, color: ColorF,
      plate = 0.50'f32): bool =
    var layout = cache.layouts.getOrDefault(id)
    if layout.isNil:
      if created >= MaxNewLayoutsPerFrame: return false
      layout = dwrite.textLayout(text, fmt, LabelWidth, LabelHeight)
      cache.layouts[id] = layout
      inc created
    let (textWidth, textHeight) = measure(layout)
    let rect = RectF(left: sx - LabelPad, top: sy - LabelPad / 2,
      right: sx + min(textWidth, LabelWidth) + LabelPad, bottom: sy + textHeight + LabelPad / 2)
    if rect.right < 0 or rect.left > viewW or rect.bottom < 0 or rect.top > viewH: return false
    if overlaps(rect): return false
    taken.add rect
    gfx.setColor(rgba(0.03, 0.04, 0.025, plate * color.a))
    gfx.fillRect(rect)
    gfx.setColor(color)
    gfx.drawLayout(sx, sy, layout)
    true

  # 1. Fokus: der Knoten selbst und seine staerksten Nachbarn haben Vorrang
  if focus >= 0:
    var ids = @[focus]
    for i in neighbors[0 ..< min(neighbors.len, FocusLabelMax)]: ids.add i
    for i in ids:
      let n = g.nodes[i]
      let (sx, sy) = cam.worldToScreen(n.shownPos[0], n.shownPos[1])
      discard place(n.id, shorten(n.title), fonts.node, sx + 9, sy - 8,
        rgba(1.0, 0.97, 0.86, 1.0), 0.75'f32)

  # 2. Themen (Fruchtkoerper): groesste zuerst, Anzahl waechst mit dem Zoom
  if cam.zoom >= FruitLabelMinZoom:
    var fruits: seq[int]
    for clusterIndex, cluster in g.clusters:
      if cluster.isFruit and cluster.rot < 0.85'f32: fruits.add clusterIndex
    fruits.sort(proc(left, second: int): int = cmp(g.clusters[second].members.len, g.clusters[left].members.len))
    let cap = clamp(int(10 * cam.zoom), 4, 30)
    var shown = 0
    for clusterIndex in fruits:
      if shown >= cap: break
      let cluster = g.clusters[clusterIndex]
      let (sx, sy) = cam.worldToScreen(cluster.cx, cluster.cy)
      let n = g.nodes[cluster.newest]
      let text = shorten(n.title) & "  ·  " & $cluster.members.len
      if place(-n.id - 1, text, fonts.fruit, sx + cluster.fruitRadius * cam.zoom * 0.7'f32,
          sy - 8, hsv(cluster.clusterHue, 0.10'f32, 1.0'f32, 0.97'f32 * (1.0'f32 - 0.8'f32 * cluster.rot)),
          0.62'f32):
        inc shown

  # 3. Einzeltitel erst im Detail, wichtigste zuerst
  if cam.zoom >= NodeLabelMinZoom:
    # nur verbundene Knoten (mit Faden oder in einem Cluster); Einzelartikel bleiben
    # stumme Punkte (Titel beim Ueberfahren/Auswaehlen)
    var connected = newSeq[bool](g.nodes.len)
    for edge in g.edges:
      connected[edge.a] = true
      connected[edge.b] = true
    var newest = 0'i64
    for n in g.nodes: newest = max(newest, n.published)
    var cands: seq[(float32, int)]
    for i, n in g.nodes:
      if not (connected[i] or n.cluster >= 0): continue
      if i == focus or n.rotShown >= 0.85'f32 or n.sprout < 1.0'f32: continue
      let (px, py) = n.shownPos
      if not cam.visibleAt(px, py, NodeRadius, viewW, viewH): continue
      let recency = clamp(1.0'f32 - float32(newest - n.published) / 259200.0'f32, 0.0'f32, 1.0'f32)
      let prio = (1.0'f32 - n.rotShown) * (0.6'f32 + 0.25'f32 * min(n.attention, 5.0'f32)) +
        0.5'f32 * recency
      cands.add (prio, i)
    cands.sort(proc(left, second: (float32, int)): int = cmp(second[0], left[0]))
    let cap = min(MaxLabelsPerFrame, int(10 * cam.zoom * cam.zoom))
    var shown = 0
    for (_, i) in cands:
      if shown >= cap: break
      let n = g.nodes[i]
      let (sx, sy) = cam.worldToScreen(n.shownPos[0], n.shownPos[1])
      if place(n.id, shorten(n.title), fonts.node, sx + 7, sy - 7,
          rgba(0.90, 0.87, 0.76, 0.92 * (1.0'f32 - 0.8'f32 * n.rotShown))):
        inc shown
