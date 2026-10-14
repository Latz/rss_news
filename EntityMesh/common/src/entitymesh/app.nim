## EntityMesh - the news as a knowledge graph. Entities (organisations, people, places, technologies, laws) are the
## nodes, their relations (co-occurrence, cooperation, acquisition, criticism) the edges, laid out by a force-directed
## simulation. The articles come from the database FeedDaemon / EchoChamber fill; the worker thread analyses them.
##
## This module is the whole application minus the window: view, selection, history, painting and input handling. The
## window code of each platform (Windows/src/entitymesh.nim, Linux/src/entitymesh.nim) feeds the `app*` entry points
## below and provides `entitymesh/platform` (timers, redraw requests, the worker's wake-up) and `entitymesh/gfx`
## (drawing primitives). The window is event driven: while the layout is moving every frame asks for the next one
## (requestRedraw), once it has settled nothing is drawn and the process idles at 0% CPU.
import std/[math, strutils, unicode, times, os, algorithm]
import ./[model, graph, worker, config, nav, uitypes, trace]
import entitymesh/[platform, gfx, settingsdlg]        # per platform (Windows/src, Linux/src)

const
  panelW = 330'f32
  topH = 56'f32
  botH = 54'f32
  MinZoom = 0.03'f32
  MaxZoom = 12'f32
  FitNodes = 400                 # F / the first view frame this many of the strongest nodes: all 25k would shrink the hubs to specks
  RevealZoom = 0.9'f32           # the satellites (nodes beyond the simulated core) fade in from this zoom on, fully 0.3 later
  StaleSnapshotSec = 1800
  AlphaSteps = 16                  ## edges are drawn in batches: alpha and width are rounded to this many / 0.25 px steps
  WidthSteps = 12
  MaxEdgesDrawn = 3500             ## level of detail: the strongest edges / nodes of a big graph are drawn, not all
  MaxNodesDrawn = 3000
  GridW = 96'f32                   ## cell of the label grid; labels are ~15 px high, a few cells wide
  GridH = 24'f32
  GridX0 = 200'f32                 ## the grid starts left of / above the window: labels reach beyond the edge
  GridY0 = 40'f32
  HoverSlackPx = 9'f32             ## how far (px) beside a node's disc the mouse still counts as on it

type
  Theme = object
    bg, panel, panelBorder, text, dim, faint, accent, tipBg, tipBorder: Color
    node: array[EntityType, Color]
    rel: array[RelKind, Color]

  HitKind = enum hkNode, hkUrl, hkType, hkBack, hkCrumb, hkGear
  Hit = object
    r: Box
    kind: HitKind
    idx: int
    url: string

  Drag = enum dgNone, dgPan, dgNode

let
  darkTheme = Theme(bg: rgb(0x14161B), panel: rgb(0x1B1E25, 0.97), panelBorder: rgb(0x2E3340), text: rgb(0xEEF0F5),
    dim: rgb(0x9BA4B5), faint: rgb(0x687083), accent: rgb(0xFFFFFF), tipBg: rgb(0x242831, 0.97), tipBorder: rgb(0x3A4150),
    node: [rgb(0x6EA8FE), rgb(0xF28B82), rgb(0x81C995), rgb(0xFDD663), rgb(0xC58AF9)],
    rel: [rgb(0x8A94A8), rgb(0x5ED1B8), rgb(0xFFA66B), rgb(0xFF6B6B)])
  lightTheme = Theme(bg: rgb(0xF3F4F7), panel: rgb(0xFFFFFF, 0.98), panelBorder: rgb(0xD5D9E2), text: rgb(0x1B1E25),
    dim: rgb(0x4A5163), faint: rgb(0x8A92A3), accent: rgb(0x000000), tipBg: rgb(0xFFFFFF, 0.98), tipBorder: rgb(0xC9CEDA),
    node: [rgb(0x2F6FE0), rgb(0xD93025), rgb(0x188038), rgb(0xB06000), rgb(0x8430CE)],
    rel: [rgb(0x6B7385), rgb(0x0E8F74), rgb(0xD9600B), rgb(0xD0312D)])

const relLabels: array[RelKind, string] = ["co-occurrence", "cooperation", "acquisition", "criticism"]

var
  theme = darkTheme
  winW, winH = 0'f32                 # client size in logical pixels
  g: Graph
  zoom = 1.0'f32
  panX, panY = 0'f32
  autoFit = true
  tZoom = 1.0'f32                    # animated view: zoom/pan glide to these
  tPanX, tPanY = 0'f32
  animView = false
  followSel = false                  # the view keeps the selected node's neighbourhood in frame while the layout moves
  firstSnapshot = true
  fade = 0'f32                       # 0..1: how strongly the focused node's neighbourhood stands out
  fadeFocus = -1
  frozen = false
  simRunning = false
  hover = -1
  selected = -1
  selectedId = -1'i64
  typeOn: array[EntityType, bool] = [true, true, true, true, true]
  mouseX, mouseY = 0'f32
  drag = dgNone
  dragNode = -1
  downX, downY = 0'f32
  moved = false
  status = "Starting…"
  detail: UiMsg                      # umDetail of the selected entity (kind umStatus while there is none)
  hits: seq[Hit]
  lastSnapshotAt = 0'i64
  snapArticles = 0                   # articles the last snapshot is based on ...
  snapPending = false                # ... and whether more are still waiting for their analysis
  nodeLimit = 5000
  glassOn = false                    # frosted glass: blur behind the window plus a translucent tint (glassAvailable only)
  glassAlpha = -1'f32                # opacity of the window surface 0.25 .. 1, < 0 = the theme's default
  isDark = true
  ai: AiCfg                          # LLM settings (gear button); empty key / disabled = no AI
  shown: seq[bool]                   # per node: its type is switched on
  vis: seq[bool]                     # per node: shown and carrying a label in the last frame; only these are drawn
  nearMask: seq[bool]                # per frame: the focused node and its neighbours (reused, not reallocated)
  placed: seq[Box]                   # per frame: the label rectangles already taken
  toDraw: seq[tuple[i: int, big: bool, r: Box]]
  labelName: seq[string]             # per node: the name clipped for display (once per snapshot) ...
  labelLen: seq[float32]             # ... and its length in runes
  visList: seq[int32]                # the labelled nodes of the frame, in index order
  gridHead, gridNext, gridRect: seq[int32]   # label overlap test: cells of GridW x GridH px holding the placed rectangles
  gridCols, gridRows = 0
  edgeBuf: seq[seq[float32]]         # the plain edges of a frame by (relation, alpha step, width step): one stroke each
  edgeUsed: seq[int]
  arrows: seq[tuple[x0, y0, x1, y1, gap, alpha: float32, kind: RelKind]]
  hoverId = -1'i64                   # the hovered entity: survives a new snapshot
  edgeCand: seq[(float32, int32)]               # per frame: the edges between two labelled nodes, strongest first
  hot = 2'f32                        # heat from which a node glows: the top tenth only
  navStack: NavStack
  overview: NavState                 # the view the user had before the first click (restored by Esc / "back" to the overview)
  hasOverview = false
  paintCount, paintTicks: int64

proc withAlpha(c: Color, a: float32): Color = Color(r: c.r, g: c.g, b: c.b, a: a)

proc ago(ts: int64): string =
  let s = max(0'i64, getTime().toUnix - ts)
  if s < 90: "just now"
  elif s < 3600: $(s div 60) & " min ago"
  elif s < 86400: $(s div 3600) & " h ago"
  else: $(s div 86400) & " d ago"

proc approxW(s: string, size: float32): float32 = float32(s.runeLen) * size * 0.56'f32

proc clip(s: string, maxRunes: int): string =
  if s.runeLen <= maxRunes: s else: s.runeSubStr(0, maxRunes - 1) & "…"

# ---- view -----------------------------------------------------------------------------------------------------------
proc sx(wx: float32): float32 = panX + wx * zoom
proc sy(wy: float32): float32 = panY + wy * zoom
proc wxOf(x: float32): float32 = (x - panX) / zoom
proc wyOf(y: float32): float32 = (y - panY) / zoom

proc updateRadii() =
  ## Node discs have a screen size that grows slower than the zoom; the graph keeps them in world units for picking.
  g.setRadii(zoom)

proc plotRight(): float32 = winW - (if selected >= 0: panelW else: 0'f32)

proc fitView(snap = false) =
  ## Sets the target view; the frames glide there (snap: at once).
  if g.n == 0:
    panX = winW / 2; panY = (winH + topH - botH) / 2; zoom = 1
    tPanX = panX; tPanY = panY; tZoom = 1
    return
  let (x0, y0, x1, y1) = g.bounds(0.02, FitNodes)         # the strongest nodes; the periphery is a zoom-out away
  let availW = max(100'f32, plotRight() - 60)
  let availH = max(100'f32, winH - topH - botH - 20)
  tZoom = clamp(min(availW / max(x1 - x0, 60'f32), availH / max(y1 - y0, 60'f32)), MinZoom, 2.5'f32)
  tPanX = 30 + availW / 2 - (x0 + x1) / 2 * tZoom
  tPanY = topH + 10 + availH / 2 - (y0 + y1) / 2 * tZoom
  if snap:
    zoom = tZoom; panX = tPanX; panY = tPanY
    updateRadii()
  else: animView = true

proc stepAnim(): bool =
  ## One frame of the view glide and of the focus fade; true while something still moves.
  if animView:
    let k = 0.16'f32
    zoom += (tZoom - zoom) * k
    panX += (tPanX - panX) * k
    panY += (tPanY - panY) * k
    if abs(tZoom - zoom) < 0.0005 and abs(tPanX - panX) < 0.3 and abs(tPanY - panY) < 0.3:
      zoom = tZoom; panX = tPanX; panY = tPanY
      animView = false
    updateRadii()
    result = animView
  let cur = if selected >= 0: selected else: hover
  # moving on to another node: the old neighbourhood fades out first, then the new one fades in
  let switching = cur >= 0 and cur != fadeFocus and fade > 0.02
  let want = if cur >= 0 and not switching: 1'f32 else: 0'f32
  if cur >= 0 and not switching: fadeFocus = cur
  if abs(want - fade) > 0.01:
    fade += (want - fade) * 0.12'f32
    result = true
  else: fade = want

proc rebuildShown() =
  shown.setLen(g.n)
  for i in 0 ..< g.n: shown[i] = typeOn[g.info[i].kind]

proc startSim(heat = 0'f32) =
  ## The simulation advances inside appRender: a frame is paced by the display, and while the layout sleeps no frame
  ## is requested (the window idles).
  if frozen or g.n == 0: return
  if heat > 0: g.kick(heat)                               # a snapshot has already kicked with its own heat
  simRunning = true
  requestRedraw()

proc stopSim() =
  if simRunning:
    simRunning = false
    trimMemory()                                          # the layout sleeps: hand back the pages that are not needed while idle

# ---- glass ----------------------------------------------------------------------------------------------------------
proc userAlpha(): float32 =
  ## The strength the user chose (or the theme's default), also while the glass is switched off.
  if glassAlpha >= 0: glassAlpha elif isDark: 0.72'f32 else: 0.80'f32

proc bgAlpha(): float32 =
  ## Opacity of the window surface: 1 without glass, else the user's value or the theme's default.
  if not glassOn: return 1
  userAlpha()

proc panelAlpha(): float32 =
  ## The side panel and tooltips stay readable however transparent the window is.
  clamp(bgAlpha() + 0.2'f32, 0.9'f32, 0.97'f32)

proc saveGlassSoon() =
  setTimer(TimerSave, 800)

proc applyGlass(on: bool) =
  glassOn = on and glassAvailable
  discard setGlass(glassOn)
  saveGlassSoon()
  requestRedraw()

proc stepGlass(delta: int) =
  ## Ctrl+wheel: one notch = 0.05; changing it while the glass is off switches it on.
  let cur = userAlpha()
  glassAlpha = clamp(round((cur + float32(delta) * 0.05'f32) * 20) / 20, 0.25'f32, 1'f32)
  if not glassOn: applyGlass(true) else: saveGlassSoon()
  requestRedraw()

proc appSetDark*(dark: bool) =
  isDark = dark
  theme = if dark: darkTheme else: lightTheme
  requestRedraw()

# ---- selection ------------------------------------------------------------------------------------------------------
proc focusView() =
  ## Target view: the selected node with its (visible) neighbours, as large as fits beside the panel.
  if selected < 0 or selected >= g.n: return
  var x0 = g.x[selected]
  var x1 = x0
  var y0 = g.y[selected]
  var y1 = y0
  var pad = g.radius[selected]
  for ei in g.incident(selected):
    let j = g.edges[ei].other(selected)
    if not shown[j]: continue
    x0 = min(x0, g.x[j]); x1 = max(x1, g.x[j])
    y0 = min(y0, g.y[j]); y1 = max(y1, g.y[j])
    pad = max(pad, g.radius[j])
  let availW = max(100'f32, plotRight() - 120)
  let availH = max(100'f32, winH - topH - botH - 80)
  tZoom = clamp(min(availW / max(x1 - x0 + 2 * pad, 150'f32), availH / max(y1 - y0 + 2 * pad, 150'f32)), MinZoom, 3'f32)
  tPanX = 60 + availW / 2 - (x0 + x1) / 2 * tZoom
  tPanY = topH + 40 + availH / 2 - (y0 + y1) / 2 * tZoom
  animView = true

proc captureState(): NavState =
  NavState(id: selectedId, zoom: (if animView: tZoom else: zoom), panX: (if animView: tPanX else: panX),
           panY: (if animView: tPanY else: panY), autoFit: autoFit, follow: followSel)

proc setSelection(i: int) =
  selected = i
  selectedId = if i >= 0: g.info[i].id else: -1
  detail = UiMsg(kind: umStatus)
  if i >= 0: sendCmd(Cmd(kind: ckDetail, entityId: selectedId))

proc applyState(e: NavState) =
  ## Brings a recorded view back; the frames glide there.
  autoFit = e.autoFit
  followSel = e.follow and selected >= 0
  if autoFit: fitView()
  elif followSel: focusView()
  else:
    tZoom = e.zoom; tPanX = e.panX; tPanY = e.panY
    animView = true

proc select(i: int, record = true) =
  ## record: the state that is left goes on the history ("back"). i < 0 = overview.
  if record and not (i < 0 and selectedId < 0) and not (i >= 0 and g.info[i].id == selectedId):
    let cur = captureState()
    navStack.push(cur)
    if cur.id < 0 and i >= 0:
      overview = cur
      hasOverview = true
  setSelection(i)
  if i >= 0:
    autoFit = false
    followSel = true
    focusView()
  elif hasOverview: applyState(overview)
  else:
    followSel = false
    autoFit = true                                     # back to the whole graph
    fitView()
  requestRedraw()

proc goBack*() =
  ## One step back in the history; entities that are no longer in the graph are skipped.
  while true:
    let (ok, e) = navStack.pop()
    if not ok: return
    if e.id < 0:
      setSelection(-1)
      applyState(e)
      requestRedraw()
      return
    var idx = -1
    for k in 0 ..< g.n:
      if g.info[k].id == e.id and shown[k]:
        idx = k
        break
    if idx < 0: continue
    setSelection(idx)
    applyState(e)
    requestRedraw()
    return

proc gotoCrumb(k: int) =
  ## A jump back to the k-th entity of the breadcrumb row: it and everything after it leaves the history.
  let cs = navStack.crumbs()
  if k < 0 or k >= cs.len: return
  let (id, pos) = cs[k]
  navStack.truncate(pos)
  for j in 0 ..< g.n:
    if g.info[j].id == id and shown[j]:
      setSelection(j)
      autoFit = false
      followSel = true
      focusView()
      break
  requestRedraw()

# ---- painting -------------------------------------------------------------------------------------------------------
proc drawT(s: string, font: FontId, x, y, w, h: float32, c: Color) =
  drawText(s, font, rect(x, y, w, h), c)

proc chip(x, y: float32, label: string, c: Color, on: bool, kind: HitKind, idx: int): float32 =
  ## A legend chip; returns its width.
  let w = approxW(label, 11) + 30
  fill(rect(x, y, w, 22), 11, withAlpha(theme.dim, if on: 0.16 else: 0.06))
  fillCircle(x + 12, y + 11, 4.5, if on: c else: withAlpha(theme.faint, 0.5))
  drawT(label, fSmall, x + 22, y + 3, w, 16, if on: theme.text else: theme.faint)
  hits.add Hit(r: rect(x, y, w, 22), kind: kind, idx: idx)
  w

proc drawArrow(x0, y0, x1, y1, tipGap, alpha: float32, c: Color) =
  ## Arrow head at (x1, y1) pointing away from (x0, y0), `tipGap` short of the centre.
  let dx = x1 - x0
  let dy = y1 - y0
  let d = sqrt(dx * dx + dy * dy)
  if d < tipGap + 6: return
  let ux = dx / d
  let uy = dy / d
  let tx = x1 - ux * tipGap
  let ty = y1 - uy * tipGap
  for s in [-1'f32, 1]:
    let a = s * 0.45'f32
    let ca = cos(a)
    let sa = sin(a)
    line(tx, ty, tx - (ux * ca - uy * sa) * 8, ty - (uy * ca + ux * sa) * 8, 1.5, withAlpha(c, alpha))

proc drawGear() =
  ## The settings button, bottom right: a cog made of a ring and eight teeth.
  const sz = 32'f32
  let x = winW - 16 - sz
  let y = winH - 44
  let cx = x + sz / 2
  let cy = y + sz / 2
  let over = mouseX >= x and mouseX <= x + sz and mouseY >= y and mouseY <= y + sz
  if over: fill(rect(x, y, sz, sz), 8, withAlpha(theme.dim, 0.18))
  let c = if over: theme.text else: theme.dim
  for k in 0 ..< 8:
    let a = float32(k) * PI.float32 / 4
    line(cx + cos(a) * 6.5, cy + sin(a) * 6.5, cx + cos(a) * 10, cy + sin(a) * 10, 3, c)
  strokeCircle(cx, cy, 6.5, 2.4, c)
  hits.add Hit(r: rect(x, y, sz, sz), kind: hkGear)

proc settingsDone(ok: bool, cfg: AiCfg) =
  if ok:
    ai = cfg
    saveAi(ai)
    sendCmd(Cmd(kind: ckAiReload))
    status = if ai.enabled and ai.apiKey.len > 0: "AI: " & ai.model & " – rating…" else: "AI off"
  requestRedraw()

proc openSettings() =
  showAiSettings(ai, settingsDone)

proc drawGraph(now: int64) =
  let focus = if fade > 0.01 and fadeFocus < g.n: fadeFocus else: -1
  nearMask.setLen(0)
  nearMask.setLen(g.n)
  template near: untyped = nearMask
  if focus >= 0:
    near[focus] = true
    for ei in g.incident(focus):
      near[g.edges[ei].other(focus)] = true
  let right = plotRight()
  template inView(x, y: float32): bool = x > -60 and x < right + 60 and y > topH - 60 and y < winH + 60

  # labels, decided first because only labelled nodes are shown: focus first, then the strongest nodes; a label is
  # skipped when it would overlap one already placed
  placed.setLen(0)
  toDraw.setLen(0)
  vis.setLen(0)
  vis.setLen(g.n)
  var budget = 36 + int(zoom * 40)
  let reveal = clamp((zoom - RevealZoom) / 0.3'f32, 0'f32, 1'f32)
  # a satellite that is selected or in the neighbourhood of the focus is shown at any zoom (selecting one zooms out to its relations)
  template satFade(i: int): float32 = (if i >= g.simN and not near[i] and i != selected: reveal else: 1'f32)
  gridCols = int((right + GridX0 + 200) / GridW) + 1
  gridRows = int((winH + GridY0 + 100) / GridH) + 1
  gridHead.setLen(0); gridHead.setLen(gridCols * gridRows)
  for c in gridHead.mitems: c = -1
  gridNext.setLen(0); gridRect.setLen(0)
  visList.setLen(0)
  g.visSat.setLen(0)
  template cellX(v: float32): int = clamp(int((v + GridX0) / GridW), 0, gridCols - 1)
  template cellY(v: float32): int = clamp(int((v + GridY0) / GridH), 0, gridRows - 1)
  proc place(i: int, big, draw: bool) =
    let size = if big: 12.5'f32 else: 11'f32
    let w = labelLen[i] * size * 0.56'f32 + 8
    let x = sx(g.x[i])
    let y = sy(g.y[i]) + g.radius[i] * zoom + 2
    let r = rect(x - w / 2, y, w, 15)
    let cx0 = cellX(r.left)
    let cx1 = cellX(r.right)
    let cy0 = cellY(r.top)
    let cy1 = cellY(r.bottom)
    for cy in cy0 .. cy1:
      for cx in cx0 .. cx1:
        var e = gridHead[cy * gridCols + cx]
        while e >= 0:
          let p = placed[gridRect[e]]
          if r.left < p.right and r.right > p.left and r.top < p.bottom and r.bottom > p.top: return
          e = gridNext[e]
    for cy in cy0 .. cy1:
      for cx in cx0 .. cx1:
        gridRect.add int32(placed.len)
        gridNext.add gridHead[cy * gridCols + cx]
        gridHead[cy * gridCols + cx] = int32(gridRect.high)
    placed.add r
    vis[i] = true
    visList.add int32(i)
    if i >= g.simN: g.visSat.add int32(i)
    if draw: toDraw.add (i, big, r)
  if focus >= 0:
    place(focus, true, true)
    for ei in g.incident(focus):
      let j = g.edges[ei].other(focus)
      if shown[j]: place(j, false, true)
  for i in 0 ..< g.simN:
    if budget <= 0: break
    if not shown[i] or vis[i]: continue
    let x = sx(g.x[i])
    let y = sy(g.y[i])
    if not inView(x, y): continue
    place(i, false, true)                              # with a focus the other labels fade out, see below
    dec budget
  # the satellites have a budget of their own (the core would use up a shared one) that grows with the reveal, so that
  # between RevealZoom and RevealZoom + 0.3 they appear one after the other, each fading in
  var satBudget = int(reveal * float32(24 + int(zoom * 40)))
  if reveal > 0:
    for i in g.simN ..< g.n:
      if satBudget <= 0: break
      if not shown[i] or vis[i]: continue
      let x = sx(g.x[i])
      let y = sy(g.y[i])
      if not inView(x, y): continue
      place(i, false, true)
      dec satBudget

  lap(7)
  visList.sort()                                          # index order, as the scans over all nodes had it
  g.visSatOk = true

  # edges: the strongest first up to the budget, then the ones of the focused node on top
  var drawnEdges = 0
  proc drawEdge(e: EdgeInfo, bright: bool) =
    let a = int(e.a)
    let b = int(e.b)
    if not (vis[a] and vis[b]): return
    let w = g.edgeWeight(e, now)
    if w < PruneTheta: return
    let x0 = sx(g.x[a])
    let y0 = sy(g.y[a])
    let x1 = sx(g.x[b])
    let y1 = sy(g.y[b])
    if not (inView(x0, y0) or inView(x1, y1)): return
    inc drawnEdges
    let strength = min(1'f32, w / 6)
    let fadeSat = min(satFade(a), satFade(b))
    var alpha = 0.10'f32 + 0.42'f32 * strength
    var width = 0.7'f32 + 1.6'f32 * strength
    if bright:
      alpha += (0.9'f32 - alpha) * fade
      width += 0.8 * fade
    elif focus >= 0: alpha *= 1 - 0.88'f32 * fade
    elif e.kind != rkCo: alpha = max(alpha, 0.35'f32)
    alpha *= fadeSat
    if bright:                                            # on top of the batches: straight away
      line(x0, y0, x1, y1, width, withAlpha(theme.rel[e.kind], alpha))
      if e.dir != 0 and alpha > 0.2:
        if e.dir == 1: drawArrow(x0, y0, x1, y1, g.radius[b] * zoom + 2, alpha, theme.rel[e.kind])
        else: drawArrow(x1, y1, x0, y0, g.radius[a] * zoom + 2, alpha, theme.rel[e.kind])
    else:
      let aq = int(alpha * AlphaSteps + 0.5'f32)
      if aq <= 0: return
      let key = (ord(e.kind) * (AlphaSteps + 1) + min(aq, AlphaSteps)) * WidthSteps + min(int(width * 4 + 0.5'f32), WidthSteps - 1)
      if edgeBuf.len == 0: edgeBuf.setLen((ord(high(RelKind)) + 1) * (AlphaSteps + 1) * WidthSteps)
      if edgeBuf[key].len == 0: edgeUsed.add key
      edgeBuf[key].add [x0, y0, x1, y1]
      if e.dir != 0 and alpha > 0.2:
        if e.dir == 1: arrows.add (x0, y0, x1, y1, g.radius[b] * zoom + 2, alpha, e.kind)
        else: arrows.add (x1, y1, x0, y0, g.radius[a] * zoom + 2, alpha, e.kind)
  proc flushEdges() =
    for key in edgeUsed:
      let wq = key mod WidthSteps
      let rest = key div WidthSteps
      let aq = rest mod (AlphaSteps + 1)
      let kind = RelKind(rest div (AlphaSteps + 1))
      lines(edgeBuf[key], float32(wq) / 4, withAlpha(theme.rel[kind], float32(aq) / AlphaSteps))
      edgeBuf[key].setLen(0)
    edgeUsed.setLen(0)
    for a in arrows: drawArrow(a.x0, a.y0, a.x1, a.y1, a.gap, a.alpha, theme.rel[a.kind])
    arrows.setLen(0)
  edgeCand.setLen(0)                                      # only edges between labelled nodes are drawn: look at those
  for i32 in visList:                                     # the other end comes from adjOther: no read of the (huge) edge array
    let i = int(i32)
    for q in g.adjStart[i] ..< g.adjStart[i + 1]:
      let j = int(g.adjOther[q])
      if j > i and vis[j]:
        let ei = g.adjEdge[q]
        edgeCand.add (g.edges[ei].w, ei)
  edgeCand.sort(proc(a, b: (float32, int32)): int =
    let c = cmp(b[0], a[0])
    if c != 0: c else: cmp(a[1], b[1]))
  lap(4)
  for (_, ei) in edgeCand:
    if drawnEdges >= MaxEdgesDrawn: break
    let e = g.edges[ei]
    if focus >= 0 and (int(e.a) == focus or int(e.b) == focus): continue
    drawEdge(e, false)
  flushEdges()
  if focus >= 0:
    for ei in g.incident(focus): drawEdge(g.edges[ei], true)
  lap(1)
  # nodes
  var drawnNodes = 0
  for i32 in visList:
    let i = int(i32)
    let x = sx(g.x[i])
    let y = sy(g.y[i])
    if not inView(x, y): continue
    if drawnNodes >= MaxNodesDrawn and not near[i]: continue
    inc drawnNodes
    let r = g.radius[i] * zoom
    let dim = focus >= 0 and not near[i]
    let c = theme.node[g.info[i].kind]
    if g.info[i].heat >= hot and not dim:                         # mentioned a lot within the last 48 h: a halo
      strokeCircle(x, y, r + 3 + min(5'f32, g.info[i].heat * 0.4'f32), 1.5, withAlpha(c, 0.30'f32))
    fillCircle(x, y, r, withAlpha(c, (if dim: 0.92'f32 - 0.74'f32 * fade else: 0.92'f32) * satFade(i)))
    if i == selected or i == hover:
      strokeCircle(x, y, r + 1.5, 2, theme.accent)

  lap(2)
  for t in toDraw:
    let a = (if focus < 0: 1'f32 elif near[t.i]: fade else: 1 - fade) * satFade(t.i)   # the neighbourhood fades in, the rest out
    if a < 0.03: continue
    fill(t.r, 4, withAlpha(theme.bg, 0.72'f32 * a))
    drawText(labelName[t.i], if t.big: fLabelB else: fLabel, t.r, withAlpha(theme.text, a))

proc drawTooltip() =
  let n = g.info[hover]
  var rel = 0
  for ei in g.incident(hover): inc rel
  let w = 230'f32
  let h = 56'f32
  var x = mouseX + 16
  var y = mouseY + 16
  if x + w > winW - 8: x = mouseX - w - 12
  if y + h > winH - 8: y = mouseY - h - 12
  fill(rect(x, y, w, h), 6, theme.tipBg)
  stroke(rect(x, y, w, h), 6, 1, theme.tipBorder)
  drawT(clip(n.name, 30), fHead, x + 10, y + 6, w - 20, 18, theme.text)
  drawT(typeNames[n.kind] & " · " & $n.mentions & " mentions · " & $rel & " relations", fSmall, x + 10, y + 26, w - 20, 16, theme.dim)
  drawT("last seen " & ago(n.lastSeen), fSmall, x + 10, y + 40, w - 20, 16, theme.faint)

proc drawPanel() =
  let n = g.info[selected]
  let x0 = winW - panelW
  fill(rect(x0, topH - 8, panelW, winH - topH + 8), 0, withAlpha(theme.panel, panelAlpha()))
  fill(rect(x0, topH - 8, 1, winH - topH + 8), 0, theme.panelBorder)
  var y = topH + 4
  let x = x0 + 18
  let w = panelW - 36
  let crumbList = navStack.crumbs()
  if navStack.len > 0:
    let bw = approxW("‹ Zurück", 11.5) + 22
    fill(rect(x, y, bw, 22), 11, withAlpha(theme.dim, 0.16))
    drawT("‹ Zurück", fSmall, x + 11, y + 3, bw, 16, theme.text)
    hits.add Hit(r: rect(x, y, bw, 22), kind: hkBack)
    y += 28
    if crumbList.len > 0:
      # breadcrumbs: the last entities of the path, the current one last; clicking one jumps back to it
      let cs = crumbList
      var parts: seq[(string, int)]                              # name, crumb index (-1 = the current one)
      for k, (id, _) in cs:
        var nm = "?"
        for j in 0 ..< g.n:
          if g.info[j].id == id: nm = clip(g.info[j].name, 14)
        parts.add (nm, k)
      parts.add (clip(n.name, 14), -1)
      var first = 0
      var total = 0'f32
      for q in countdown(parts.high, 0):
        total += approxW(parts[q][0], 11) + 16
        if total > w - 14:
          first = q + 1
          break
      var cx = x
      if first > 0:
        drawT("… ›", fSmall, cx, y, 30, 16, theme.faint)
        cx += 28
      for q in first .. parts.high:
        let (nm, k) = parts[q]
        let tw = approxW(nm, 11)
        drawT(nm, fSmall, cx, y, tw + 8, 16, if k < 0: theme.text else: theme.dim)
        if k >= 0: hits.add Hit(r: rect(cx, y, tw, 16), kind: hkCrumb, idx: k)
        cx += tw
        if q < parts.high:
          drawT("›", fSmall, cx + 4, y, 12, 16, theme.faint)
          cx += 16
      y += 24
  fillCircle(x + 5, y + 11, 5, theme.node[n.kind])
  drawT(clip(n.name, 30), fTitle, x + 18, y, w - 18, 24, theme.text)
  y += 28
  drawT(typeNames[n.kind] & " · " & $n.mentions & " mentions" & (if n.rated: " · AI " & $int(n.importance) & "/10" else: ""),
        fBody, x, y, w, 18, theme.dim)
  y += 18
  drawT("first seen " & ago(n.firstSeen) & " · last seen " & ago(n.lastSeen), fSmall, x, y, w, 16, theme.faint)
  y += 20
  if detail.kind == umDetail and detail.aliases.len > 0:
    drawT("also: " & clip(detail.aliases.join(", "), 44), fSmall, x, y, w, 16, theme.faint)
    y += 20
  y += 6
  drawT("RELATIONS", fSmall, x, y, w, 16, theme.faint)
  y += 20
  var rows: seq[(float32, int, int)]                              # weight, neighbour, edge
  let now = getTime().toUnix
  for ei in g.incident(selected):
    let e = g.edges[ei]
    let wv = g.edgeWeight(e, now)
    if wv >= PruneTheta: rows.add (wv, e.other(selected), ei)
  rows.sort(proc(a, b: (float32, int, int)): int = cmp(b[0], a[0]))
  if rows.len == 0: drawT("none above the threshold", fSmall, x, y, w, 16, theme.faint)
  for k in 0 ..< min(rows.len, 9):
    let (wv, j, ei) = rows[k]
    let e = g.edges[ei]
    fill(rect(x, y + 5, 3, 11), 0, theme.rel[e.kind])
    var arrow = ""
    if e.dir != 0: arrow = (if (e.dir == 1) == (int(e.a) == selected): "→ " else: "← ")
    drawT(arrow & clip(g.info[j].name, 26), fBody, x + 10, y, w - 70, 18, if shown[j]: theme.text else: theme.faint)
    drawT(formatFloat(wv, ffDecimal, 1), fRight, x + w - 56, y, 56, 18, theme.faint)
    hits.add Hit(r: rect(x, y, w, 20), kind: hkNode, idx: j)
    y += 21
  if rows.len > 9:
    drawT("+ " & $(rows.len - 9) & " more", fSmall, x, y, w, 16, theme.faint)
    y += 18
  y += 10
  drawT("RECENT HEADLINES", fSmall, x, y, w, 16, theme.faint)
  y += 20
  if detail.kind != umDetail: drawT("loading…", fSmall, x, y, w, 16, theme.faint)
  elif detail.headlines.len == 0: drawT("no articles", fSmall, x, y, w, 16, theme.faint)
  else:
    for hl in detail.headlines:
      if y + 52 > winH - 52: break                    # the gear sits bottom right
      drawT(hl.title, fBody, x, y, w, 34, theme.text)
      drawT(hl.domain & " · " & ago(hl.publishedAt), fSmall, x, y + 34, w, 16, theme.faint)
      hits.add Hit(r: rect(x, y, w, 50), kind: hkUrl, url: hl.url)
      y += 56

proc paint() =
  let t0 = nowMs()
  lap(-1)
  if not beginFrame(withAlpha(theme.bg, bgAlpha())): return
  hits.setLen(0)
  lap(0)
  let now = getTime().toUnix
  if g.n > 0: drawGraph(now)
  lap(3)
  # header
  drawT("EntityMesh", fTitle, 18, 12, 300, 24, theme.text)
  drawT(status, fSmall, 18, 36, max(100'f32, winW - 36), 16, theme.faint)
  if snapArticles > 0:                                    # green = every article analysed, red = still working
    let working = snapPending or status.startsWith("Analysing")
    drawT($snapArticles & " articles analysed", fSmall, 124, 17, 260, 16,
          if working: rgb(0xE5534B) else: rgb(0x3FB950))
  if g.simN < g.n:
    drawT("simulating the strongest " & $g.simN & " of " & $g.n & " · zoom " & formatFloat(zoom, ffDecimal, 2) & (if zoom < RevealZoom: " · the rest appears from " & formatFloat(RevealZoom, ffDecimal, 1) else: " · the rest is shown"), fSmall, 124, 1, 700, 16, theme.faint)
  if g.n == 0:
    drawT(if status.startsWith("Starting"): "Loading…" else: "Nothing to show yet", fTitle, 0, winH / 2 - 14, plotRight(), 28, theme.faint)
  # legend
  var lx = 18'f32
  let ly = winH - 36
  for t in EntityType:
    lx += chip(lx, ly, $(ord(t) + 1) & " " & typeNames[t], theme.node[t], typeOn[t], hkType, ord(t)) + 6
  lx += 14
  for k in RelKind:
    fill(rect(lx, ly + 10, 16, 2.5), 0, theme.rel[k])
    drawT(relLabels[k], fSmall, lx + 22, ly + 3, 120, 16, theme.faint)
    lx += 30 + approxW(relLabels[k], 11)
  let hint = "wheel zoom · drag pan / move node · click select · Backspace back · " &
             (if glassAvailable: "Ctrl+wheel / G glass · " else: "") & "F fit · N node count · Space freeze · R refresh"
  drawT(hint, fRight, plotRight() - 16 - 700, 14, 700, 16, theme.faint)
  if selected >= 0: drawPanel()
  elif hover >= 0 and drag == dgNone: drawTooltip()
  if selected >= 0 and hover >= 0 and hover != selected and drag == dgNone and mouseX < winW - panelW: drawTooltip()
  drawGear()
  lap(5)
  if not endFrame(): requestRedraw()                   # the target was lost: draw again on a new one
  lap(6)
  paintTicks += nowMs() - t0
  inc paintCount
  if traceOn and paintCount mod 60 == 0:
    var parts = ""
    for k in 0 .. 7: parts.add " " & lapNames[k] & "=" & formatFloat(lapSum[k] / float(paintCount), ffDecimal, 1)
    stage("paint avg " & formatFloat(paintTicks.float / paintCount.float, ffDecimal, 1) & " ms over " & $paintCount & " frames:" & parts)

proc appRender*() =
  ## One frame: the layout advances (when it is moving), the view glides, the window is painted; while something still
  ## moves the next frame is requested.
  if simRunning:
    let now = getTime().toUnix
    var more = g.tick(now)
    if more and g.n < 600: more = g.tick(now)           # small graphs settle at twice the speed
    if autoFit and (g.ticks mod 6 == 0 or not more): fitView()
    elif followSel and (g.ticks mod 6 == 0 or not more): focusView()
    if not more: stopSim()
  let animating = stepAnim()
  paint()
  if (simRunning or animating) and not frameOccluded(): requestRedraw()

# ---- messages -------------------------------------------------------------------------------------------------------
proc appUiMsg*() =
  ## The worker has posted something (platform.postUi): take it all.
  while true:
    let (ok, m) = pollUi()
    if not ok: break
    stage("worker msg " & $m.kind)
    case m.kind
    of umSnapshot:
      g.setSnapshot(m.snap)
      lastSnapshotAt = getTime().toUnix
      snapArticles = m.snap.articles
      snapPending = m.snap.pending
      hover = -1
      selected = -1
      if hoverId >= 0:                                   # the selection and the hover survive a new snapshot by id
        for i in 0 ..< g.n:
          if g.info[i].id == hoverId: hover = i
        if hover < 0: hoverId = -1
      if selectedId >= 0:
        for i in 0 ..< g.n:
          if g.info[i].id == selectedId: selected = i
        if selected < 0: selectedId = -1
      rebuildShown()
      updateRadii()
      labelName.setLen(g.n); labelLen.setLen(g.n)
      for i in 0 ..< g.n:
        labelName[i] = clip(g.info[i].name, 34)
        labelLen[i] = float32(labelName[i].runeLen)
      var heats: seq[float32]
      for i in 0 ..< g.n: heats.add g.info[i].heat
      heats.sort()
      hot = max(2'f32, if heats.len > 0: heats[heats.len * 9 div 10] else: 0'f32)
      if autoFit: fitView(firstSnapshot)
      elif followSel: focusView()
      firstSnapshot = false
      startSim()
      stage("snapshot " & $g.n & " nodes")
    of umStatus: status = m.text
    of umDetail:
      if m.entityId == selectedId: detail = m
  requestRedraw()

proc hitTest(x, y: float32): int =
  for k in countdown(hits.len - 1, 0):
    let r = hits[k].r
    if x >= r.left and x <= r.right and y >= r.top and y <= r.bottom: return k
  -1

proc nodeAt(x, y: float32): int =
  if g.n == 0 or (selected >= 0 and x > winW - panelW) or y > winH - botH + 10 or y < topH - 20: return -1
  g.pick(wxOf(x), wyOf(y), HoverSlackPx / zoom, if vis.len == g.n: vis else: shown)   # only labelled nodes are drawn

proc toggleType(t: int) =
  typeOn[EntityType(t)] = not typeOn[EntityType(t)]
  rebuildShown()
  if selected >= 0 and not shown[selected]: select(-1)
  hover = -1
  requestRedraw()

proc appResize*(w, h: float32) =
  ## The client size in logical pixels.
  if w <= 0 or h <= 0: return                         # minimised
  winW = w
  winH = h
  if autoFit: fitView(true)
  requestRedraw()

proc appWheel*(notches, cx, cy: float32, ctrl: bool) =
  ## One notch of the wheel = 1; positive zooms in. Ctrl+wheel changes the glass.
  if ctrl and glassAvailable:
    stepGlass(if notches > 0: 1 else: -1)
    return
  let nz = clamp(zoom * pow(1.18'f32, notches), MinZoom, MaxZoom)
  panX = cx - (cx - panX) * nz / zoom
  panY = cy - (cy - panY) * nz / zoom
  zoom = nz
  autoFit = false
  followSel = false
  animView = false
  updateRadii()
  requestRedraw()

proc appKey*(k: Key) =
  case k
  of kType1 .. kType5: toggleType(ord(k) - ord(kType1))
  of kF, kHome:
    autoFit = true
    followSel = false
    fitView()
    requestRedraw()
  of kSpace:
    frozen = not frozen
    if frozen: stopSim() else: startSim(0.08)
    status = if frozen: "Layout frozen (Space to continue)" else: status
    requestRedraw()
  of kR, kF5:
    sendCmd(Cmd(kind: ckRefresh))
  of kN:                                                  # how many nodes
    let steps = [150, 300, 500, 1000, 2500, 5000, 10000, 25000]
    var i = 0
    while i < steps.high and steps[i] <= nodeLimit: inc i
    nodeLimit = if steps[i] > nodeLimit: steps[i] else: steps[0]
    status = "Showing up to " & $nodeLimit & " entities…"
    sendCmd(Cmd(kind: ckLimit, value: nodeLimit))
    requestRedraw()
  of kG:
    if glassAvailable: applyGlass(not glassOn)
  of kBackspace: goBack()
  of kEscape: select(-1)
  of kPlus: appWheel(1, plotRight() / 2, (winH + topH) / 2, false)
  of kMinus: appWheel(-1, plotRight() / 2, (winH + topH) / 2, false)
  of kNone: discard

proc appMouseMove*(x, y: float32, leftDown: bool) =
  mouseX = x
  mouseY = y
  if leftDown and drag != dgNone:
    if abs(mouseX - downX) + abs(mouseY - downY) > 4: moved = true
    if moved:
      if drag == dgPan:
        panX += mouseX - downX; panY += mouseY - downY
        downX = mouseX; downY = mouseY
        autoFit = false
        followSel = false
        animView = false
      elif drag == dgNode:
        g.moveTo(dragNode, wxOf(mouseX), wyOf(mouseY))
        g.kick(0.25)
        simRunning = not frozen
      requestRedraw()
  else:
    let nh = if hitTest(mouseX, mouseY) >= 0: -1 else: nodeAt(mouseX, mouseY)
    if nh != hover or nh >= 0:
      hover = nh
      hoverId = if nh >= 0: g.info[nh].id else: -1
      requestRedraw()

proc appMouseLeave*() =
  if hover >= 0:
    hover = -1
    hoverId = -1
    requestRedraw()

proc appMouseDown*(x, y: float32) =
  mouseX = x
  mouseY = y
  downX = x; downY = y
  moved = false
  let hk = hitTest(x, y)
  if hk >= 0 or (selected >= 0 and x > winW - panelW): drag = dgNone      # the panel is not the background
  else:
    let n = nodeAt(x, y)
    if n >= 0:
      drag = dgNode
      dragNode = n
      g.pinned[n] = true
    else: drag = dgPan

proc appMouseUp*(x, y: float32) =
  mouseX = x
  mouseY = y
  let was = drag
  drag = dgNone
  if was == dgNode:
    g.pinned[dragNode] = false
    if moved:
      g.kick(0.25)
      simRunning = not frozen
    elif dragNode < g.n: select(dragNode)
  elif was == dgPan:
    if not moved: select(-1)
  else:
    let k = hitTest(x, y)
    if k >= 0:
      let hit = hits[k]
      case hit.kind
      of hkType: toggleType(hit.idx)
      of hkNode:
        if hit.idx < g.n:
          if not shown[hit.idx]: toggleType(ord(g.info[hit.idx].kind))
          select(hit.idx)
      of hkUrl: openUrl(hit.url)
      of hkBack: goBack()
      of hkCrumb: gotoCrumb(hit.idx)
      of hkGear: openSettings()
  requestRedraw()

proc appDblClick*(x, y: float32) =
  if nodeAt(x, y) < 0:
    autoFit = true
    followSel = false
    fitView()
    requestRedraw()

proc appActivate*() =
  ## The window came to the front.
  requestRedraw()                                         # the edges have decayed while the window was away
  if lastSnapshotAt > 0 and getTime().toUnix - lastSnapshotAt > StaleSnapshotSec:
    sendCmd(Cmd(kind: ckRefresh))

proc appTimer*(id: int) =
  if id == TimerSave: saveGlass(glassOn, userAlpha().float)
  elif id == TimerHour:
    requestRedraw()                                       # edge weights keep decaying
    setTimer(TimerHour, 3_600_000)

proc appInit*() =
  ## Settings, the stored layout and the worker; call it once the window exists (the first picture then waits for
  ## nothing: the database is opened while the graphics are set up).
  if existsEnv("ENTITYMESH_SIM_NODES"):
    try: simNodes = parseInt(getEnv("ENTITYMESH_SIM_NODES"))
    except ValueError: discard
  let settings = loadSettings()
  glassOn = settings.glass and glassAvailable
  glassAlpha = float32(settings.glassAlpha)
  ai = loadAi()
  discard setGlass(glassOn)
  g.seed = loadLayout(layoutPath())
  startWorker()
  setTimer(TimerHour, 3_600_000)

proc appShutdown*() =
  saveGlass(glassOn, userAlpha().float)
  g.saveLayout(layoutPath())
  stopWorker()
