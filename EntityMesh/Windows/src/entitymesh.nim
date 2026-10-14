## EntityMesh - the news as a knowledge graph. Entities (organisations, people, places, technologies, laws) are the
## nodes, their relations (co-occurrence, cooperation, acquisition, criticism) the edges, laid out by a force-directed
## simulation and drawn with Direct2D. The articles come from the database FeedDaemon / EchoChamber fill; the worker
## thread analyses them. The window is message driven: while the layout is moving a 16 ms timer runs, once it has
## settled the timer is killed and the process waits in GetMessage (0% CPU).
import std/[math, strutils, unicode, times, os, algorithm]
import winim/lean
import winim/inc/shellapi
import winsys
import entitymesh/[d2d, model, graph, worker, config, nav, glass, settingsdlg]
from wingpu import Gpu, initGpu, resizeGpu, releaseGpu, beginFrame, endDrawFrame, presentFrame, Occluded, rgbColor

proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const
  WM_DPICHANGED = 0x02E0
  timerHour = 2
  timerSave = 3
  panelW = 330'f32
  topH = 56'f32
  botH = 54'f32
  MinZoom = 0.03'f32
  MaxZoom = 12'f32
  FitNodes = 400                 # F / the first view frame this many of the strongest nodes: all 25k would shrink the hubs to specks
  RevealZoom = 0.9'f32           # the satellites (nodes beyond the simulated core) fade in from this zoom on, fully 0.3 later
  StaleSnapshotSec = 1800
  MaxEdgesDrawn = 3500             ## level of detail: the strongest edges / nodes of a big graph are drawn, not all
  MaxNodesDrawn = 3000
  HoverSlackPx = 9'f32             ## how far (px) beside a node's disc the mouse still counts as on it

type
  Theme = object
    bg, panel, panelBorder, text, dim, faint, accent, tipBg, tipBorder: D2DColor
    node: array[EntityType, D2DColor]
    rel: array[RelKind, D2DColor]

  HitKind = enum hkNode, hkUrl, hkType, hkBack, hkCrumb, hkGear
  Hit = object
    r: D2DRect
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
  hwnd: HWND
  dwF, rt, br: Com
  gpu: Gpu                          # wingpu: D3D11 + Direct2D device context + DirectComposition swapchain
  fTitle, fHead, fBody, fSmall, fLabel, fLabelB, fRight: Com
  theme = darkTheme
  scale = 1.0'f32
  winW, winH = 0'f32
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
  moved, tracking = false
  status = "Starting…"
  detail: UiMsg                      # umDetail of the selected entity (kind umStatus while there is none)
  hits: seq[Hit]
  lastSnapshotAt = 0'i64
  snapArticles = 0                   # articles the last snapshot is based on ...
  snapPending = false                # ... and whether more are still waiting for their analysis
  nodeLimit = 5000
  glassOn = true                     # frosted glass: blur behind the window plus a translucent tint
  glassAlpha = -1'f32                # opacity of the window surface 0.25 .. 1, < 0 = the theme's default
  isDark = true
  pxW, pxH = 1'i32                   # client size in pixels
  occluded = false                   # the last Present found the window hidden: do not spin the paint loop
  ai: AiCfg                          # LLM settings (gear button); empty key / disabled = no AI
  shown: seq[bool]                   # per node: its type is switched on
  vis: seq[bool]                     # per node: shown and carrying a label in the last frame; only these are drawn
  nearMask: seq[bool]                # per frame: the focused node and its neighbours (reused, not reallocated)
  placed: seq[D2DRect]               # per frame: the label rectangles already taken
  toDraw: seq[tuple[i: int, big: bool, r: D2DRect, text: string]]
  hoverId = -1'i64                   # the hovered entity: survives a new snapshot
  edgeCand: seq[int32]               # per frame: the edges between two labelled nodes, strongest first
  hot = 2'f32                        # heat from which a node glows: the top tenth only

let traceOn = existsEnv("ENTITYMESH_TRACE")

proc stage(name: string) =
  ## ENTITYMESH_TRACE=1: append "ms since process creation  stage" to %TEMP%\entitymesh_trace.txt
  if not traceOn: return
  var c, e, k, u, now: FILETIME
  discard GetProcessTimes(GetCurrentProcess(), addr c, addr e, addr k, addr u)
  GetSystemTimeAsFileTime(addr now)
  let t0 = (uint64(c.dwHighDateTime) shl 32) or uint64(c.dwLowDateTime)
  let t1 = (uint64(now.dwHighDateTime) shl 32) or uint64(now.dwLowDateTime)
  let f = open(getTempDir() / "entitymesh_trace.txt", fmAppend)
  f.writeLine($(int((t1 - t0) div 10000)) & " ms  " & name)
  f.close()

var lapAt: int64
var lapSum: array[8, float]
var lapNames = ["clear", "edges", "nodes", "labels", "header+legend", "panel/tip", "endDraw", ""]
proc lap(slot: int) =
  ## ENTITYMESH_TRACE: accumulates the time since the previous lap() into slot.
  if not traceOn: return
  var now, freq: LARGE_INTEGER
  QueryPerformanceCounter(addr now)
  QueryPerformanceFrequency(addr freq)
  if slot >= 0: lapSum[slot] += float(now.QuadPart - lapAt) * 1000 / float(freq.QuadPart)
  lapAt = now.QuadPart

proc loInt(v: uint64): int = int(cast[int16](uint16(v and 0xFFFF'u64)))
proc hiInt(v: uint64): int = int(cast[int16](uint16((v shr 16) and 0xFFFF'u64)))

proc withAlpha(c: D2DColor, a: float32): D2DColor = D2DColor(r: c.r, g: c.g, b: c.b, a: a)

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

proc invalidate() = InvalidateRect(hwnd, nil, FALSE)

proc updateRadii() =
  ## Node discs have a screen size that grows slower than the zoom; the graph keeps them in world units for picking.
  let sq = sqrt(zoom)
  for i in 0 ..< g.n:
    g.radius[i] = clamp(radiusOf(g.info[i]) * sq, 3'f32, 46'f32) / zoom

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
  ## The simulation advances inside WM_PAINT: EndDraw waits for the display, so frames are paced by it, and while
  ## the layout sleeps nothing is invalidated (the message loop idles).
  if frozen or g.n == 0: return
  if heat > 0: g.kick(heat)                               # a snapshot has already kicked with its own heat
  simRunning = true
  invalidate()

proc stopSim() =
  if simRunning:
    simRunning = false
    # the layout sleeps: hand the pages that are not needed while idle back to the system
    discard SetProcessWorkingSetSize(GetCurrentProcess(), cast[SIZE_T](-1), cast[SIZE_T](-1))

# ---- Direct2D resources ---------------------------------------------------------------------------------------------
proc releaseTarget() =
  releaseGpu(gpu)
  rt = nil
  br = nil

proc createTarget(): bool =
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  pxW = max(1, rc.right)
  pxH = max(1, rc.bottom)
  if not initGpu(gpu, hwnd, pxW, pxH, [rgbColor(0xFFFFFF)]): return false
  # the device context has the vtable of a render target: the d2d.nim drawing procs work on it unchanged
  rt = cast[Com](gpu.deviceContext)
  br = cast[Com](gpu.brushes[0])
  setDpi(rt, 96 * scale)
  setTextAA(rt, 1)
  true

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
  SetTimer(hwnd, timerSave, 800, nil)

proc setGlass(on: bool) =
  glassOn = on
  discard enableBlurBehind(hwnd, on)
  saveGlassSoon()
  invalidate()

proc stepGlass(delta: int) =
  ## Ctrl+wheel: one notch = 0.05; changing it while the glass is off switches it on.
  let cur = userAlpha()
  glassAlpha = clamp(round((cur + float32(delta) * 0.05'f32) * 20) / 20, 0.25'f32, 1'f32)
  if not glassOn: setGlass(true) else: saveGlassSoon()
  invalidate()

proc refreshTheme() =
  let dark = systemUsesDark()
  isDark = dark
  theme = if dark: darkTheme else: lightTheme
  var flag: DWORD = if dark: 1 else: 0
  discard DwmSetWindowAttribute(hwnd, 20, addr flag, 4)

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

var
  navStack: NavStack
  overview: NavState                 # the view the user had before the first click (restored by Esc / "back" to the overview)
  hasOverview = false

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
  invalidate()

proc goBack() =
  ## One step back in the history; entities that are no longer in the graph are skipped.
  while true:
    let (ok, e) = navStack.pop()
    if not ok: return
    if e.id < 0:
      setSelection(-1)
      applyState(e)
      invalidate()
      return
    var idx = -1
    for k in 0 ..< g.n:
      if g.info[k].id == e.id and shown[k]:
        idx = k
        break
    if idx < 0: continue
    setSelection(idx)
    applyState(e)
    invalidate()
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
  invalidate()

# ---- painting -------------------------------------------------------------------------------------------------------
proc setC(c: D2DColor) = setColor(br, c)

proc drawT(s: string, fmt: Com, x, y, w, h: float32, c: D2DColor) =
  setC(c)
  drawText(rt, s, fmt, rect(x, y, w, h), br)

proc chip(x, y: float32, label: string, c: D2DColor, on: bool, kind: HitKind, idx: int): float32 =
  ## A legend chip; returns its width.
  let w = approxW(label, 11) + 30
  setC(withAlpha(theme.dim, if on: 0.16 else: 0.06))
  fillRound(rt, rect(x, y, w, 22), 11, br)
  setC(if on: c else: withAlpha(theme.faint, 0.5))
  fillEllipse(rt, x + 12, y + 11, 4.5, br)
  drawT(label, fSmall, x + 22, y + 3, w, 16, if on: theme.text else: theme.faint)
  hits.add Hit(r: rect(x, y, w, 22), kind: kind, idx: idx)
  w

proc drawArrow(x0, y0, x1, y1, tipGap, alpha: float32, c: D2DColor) =
  ## Arrow head at (x1, y1) pointing away from (x0, y0), `tipGap` short of the centre.
  let dx = x1 - x0
  let dy = y1 - y0
  let d = sqrt(dx * dx + dy * dy)
  if d < tipGap + 6: return
  let ux = dx / d
  let uy = dy / d
  let tx = x1 - ux * tipGap
  let ty = y1 - uy * tipGap
  setC(withAlpha(c, alpha))
  for s in [-1'f32, 1]:
    let a = s * 0.45'f32
    let ca = cos(a)
    let sa = sin(a)
    drawLine(rt, tx, ty, tx - (ux * ca - uy * sa) * 8, ty - (uy * ca + ux * sa) * 8, 1.5, br)

proc drawGear() =
  ## The settings button, bottom right: a cog made of a ring and eight teeth.
  const sz = 32'f32
  let x = winW - 16 - sz
  let y = winH - 44
  let cx = x + sz / 2
  let cy = y + sz / 2
  let over = mouseX >= x and mouseX <= x + sz and mouseY >= y and mouseY <= y + sz
  if over:
    setC(withAlpha(theme.dim, 0.18))
    fillRound(rt, rect(x, y, sz, sz), 8, br)
  setC(if over: theme.text else: theme.dim)
  for k in 0 ..< 8:
    let a = float32(k) * PI.float32 / 4
    drawLine(rt, cx + cos(a) * 6.5, cy + sin(a) * 6.5, cx + cos(a) * 10, cy + sin(a) * 10, 3, br)
  strokeEllipse(rt, cx, cy, 6.5, 2.4, br)
  hits.add Hit(r: rect(x, y, sz, sz), kind: hkGear)

proc openSettings() =
  let (ok, cfg) = showAiSettings(hwnd, ai, scale)
  if ok:
    ai = cfg
    saveAi(ai)
    sendCmd(Cmd(kind: ckAiReload))
    status = if ai.enabled and ai.apiKey.len > 0: "AI: " & ai.model & " – rating…" else: "AI off"
  invalidate()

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
  let sqz = sqrt(zoom)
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
  proc place(i: int, big, draw: bool) =
    let name = clip(g.info[i].name, 34)                # clipped once; the draw loop below reuses it
    let size = if big: 12.5'f32 else: 11'f32
    let w = approxW(name, size) + 8
    let x = sx(g.x[i])
    let y = sy(g.y[i]) + g.radius[i] * zoom + 2
    let r = rect(x - w / 2, y, w, 15)
    for p in placed:
      if r.left < p.right and r.right > p.left and r.top < p.bottom and r.bottom > p.top: return
    placed.add r
    vis[i] = true
    if draw: toDraw.add (i, big, r, name)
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
    setC(withAlpha(theme.rel[e.kind], alpha))
    drawLine(rt, x0, y0, x1, y1, width, br)
    if e.dir != 0 and alpha > 0.2:
      if e.dir == 1: drawArrow(x0, y0, x1, y1, g.radius[b] * zoom + 2, alpha, theme.rel[e.kind])
      else: drawArrow(x1, y1, x0, y0, g.radius[a] * zoom + 2, alpha, theme.rel[e.kind])
  edgeCand.setLen(0)                                      # only edges between labelled nodes are drawn: look at those
  for i in 0 ..< g.n:
    if not vis[i]: continue
    for ei in g.incident(i):
      if int(g.edges[ei].a) == i and vis[int(g.edges[ei].b)]: edgeCand.add int32(ei)
  edgeCand.sort(proc(a, b: int32): int = cmp(g.edges[b].w, g.edges[a].w))
  for ei in edgeCand:
    if drawnEdges >= MaxEdgesDrawn: break
    let e = g.edges[ei]
    if focus >= 0 and (int(e.a) == focus or int(e.b) == focus): continue
    drawEdge(e, false)
  if focus >= 0:
    for ei in g.incident(focus): drawEdge(g.edges[ei], true)
  lap(1)
  # nodes
  var drawnNodes = 0
  for i in 0 ..< g.n:
    if not vis[i]: continue
    let x = sx(g.x[i])
    let y = sy(g.y[i])
    if not inView(x, y): continue
    if drawnNodes >= MaxNodesDrawn and not near[i]: continue
    inc drawnNodes
    let r = g.radius[i] * zoom
    let dim = focus >= 0 and not near[i]
    let c = theme.node[g.info[i].kind]
    if g.info[i].heat >= hot and not dim:                         # mentioned a lot within the last 48 h: a halo
      setC(withAlpha(c, 0.30'f32))
      strokeEllipse(rt, x, y, r + 3 + min(5'f32, g.info[i].heat * 0.4'f32), 1.5, br)
    setC(withAlpha(c, (if dim: 0.92'f32 - 0.74'f32 * fade else: 0.92'f32) * satFade(i)))
    fillEllipse(rt, x, y, r, br)
    if i == selected or i == hover:
      setC(theme.accent)
      strokeEllipse(rt, x, y, r + 1.5, 2, br)

  lap(2)
  for t in toDraw:
    let a = (if focus < 0: 1'f32 elif near[t.i]: fade else: 1 - fade) * satFade(t.i)   # the neighbourhood fades in, the rest out
    if a < 0.03: continue
    setC(withAlpha(theme.bg, 0.72'f32 * a))
    fillRound(rt, t.r, 4, br)
    setC(withAlpha(theme.text, a))
    drawText(rt, t.text, if t.big: fLabelB else: fLabel, t.r, br)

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
  setC(theme.tipBg)
  fillRound(rt, rect(x, y, w, h), 6, br)
  setC(theme.tipBorder)
  strokeRound(rt, rect(x, y, w, h), 6, 1, br)
  drawT(clip(n.name, 30), fHead, x + 10, y + 6, w - 20, 18, theme.text)
  drawT(typeNames[n.kind] & " · " & $n.mentions & " mentions · " & $rel & " relations", fSmall, x + 10, y + 26, w - 20, 16, theme.dim)
  drawT("last seen " & ago(n.lastSeen), fSmall, x + 10, y + 40, w - 20, 16, theme.faint)

proc drawPanel() =
  let n = g.info[selected]
  let x0 = winW - panelW
  setC(withAlpha(theme.panel, panelAlpha()))
  fillRect(rt, rect(x0, topH - 8, panelW, winH - topH + 8), br)
  setC(theme.panelBorder)
  fillRect(rt, rect(x0, topH - 8, 1, winH - topH + 8), br)
  var y = topH + 4
  let x = x0 + 18
  let w = panelW - 36
  let crumbList = navStack.crumbs()
  if navStack.len > 0:
    let bw = approxW("‹ Zurück", 11.5) + 22
    setC(withAlpha(theme.dim, 0.16))
    fillRound(rt, rect(x, y, bw, 22), 11, br)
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
  setC(theme.node[n.kind])
  fillEllipse(rt, x + 5, y + 11, 5, br)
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
    setC(theme.rel[e.kind])
    fillRect(rt, rect(x, y + 5, 3, 11), br)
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

var paintCount, paintTicks: int64

proc paint() =
  if rt == nil and not createTarget(): return
  if not resizeGpu(gpu, pxW, pxH):
    releaseTarget()
    invalidate()
    return
  setDpi(rt, 96 * scale)
  let t0 = GetTickCount64()
  lap(-1)
  beginFrame(gpu)
  clear(rt, withAlpha(theme.bg, bgAlpha()))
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
    setC(theme.faint)
  # legend
  var lx = 18'f32
  let ly = winH - 36
  for t in EntityType:
    lx += chip(lx, ly, $(ord(t) + 1) & " " & typeNames[t], theme.node[t], typeOn[t], hkType, ord(t)) + 6
  lx += 14
  for k in RelKind:
    setC(theme.rel[k])
    fillRect(rt, rect(lx, ly + 10, 16, 2.5), br)
    drawT(relLabels[k], fSmall, lx + 22, ly + 3, 120, 16, theme.faint)
    lx += 30 + approxW(relLabels[k], 11)
  let hint = "wheel zoom · drag pan / move node · click select · Backspace back · Ctrl+wheel / G glass · F fit · N node count · Space freeze · R refresh"
  drawT(hint, fRight, plotRight() - 16 - 700, 14, 700, 16, theme.faint)
  if selected >= 0: drawPanel()
  elif hover >= 0 and drag == dgNone: drawTooltip()
  if selected >= 0 and hover >= 0 and hover != selected and drag == dgNone and mouseX < winW - panelW: drawTooltip()
  drawGear()
  lap(5)
  let hr = endDrawFrame(gpu)
  if hr < 0:
    releaseTarget()                                   # device lost / target must be rebuilt
    invalidate()
  else:
    let ph = presentFrame(gpu)                        # paced to the display
    occluded = ph == Occluded
    if ph < 0:
      releaseTarget()
      invalidate()
  lap(6)
  paintTicks += int64(GetTickCount64() - t0)
  inc paintCount
  if traceOn and paintCount mod 60 == 0:
    var parts = ""
    for k in 0 .. 6: parts.add " " & lapNames[k] & "=" & formatFloat(lapSum[k] / float(paintCount), ffDecimal, 1)
    stage("paint avg " & formatFloat(paintTicks.float / paintCount.float, ffDecimal, 1) & " ms over " & $paintCount & " frames:" & parts)

# ---- messages -------------------------------------------------------------------------------------------------------
proc drainWorker() =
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
  invalidate()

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
  invalidate()

proc openUrl(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    discard ShellExecuteW(0, "open", url, nil, nil, SW_SHOWNORMAL)

proc onSize(w, h: int) =
  if w <= 0 or h <= 0: return                         # minimised
  occluded = false
  pxW = int32(w)
  pxH = int32(h)
  winW = float32(w) / scale
  winH = float32(h) / scale
  if autoFit: fitView(true)
  invalidate()

proc onWheel(delta: int, cx, cy: float32) =
  let f = pow(1.18'f32, float32(delta) / 120)
  let nz = clamp(zoom * f, MinZoom, MaxZoom)
  panX = cx - (cx - panX) * nz / zoom
  panY = cy - (cy - panY) * nz / zoom
  zoom = nz
  autoFit = false
  followSel = false
  animView = false
  updateRadii()
  invalidate()

proc onKey(vk: int) =
  case vk
  of 0x31 .. 0x35: toggleType(vk - 0x31)
  of 0x46, VK_HOME:                                       # F
    autoFit = true
    followSel = false
    fitView()
    invalidate()
  of VK_SPACE:
    frozen = not frozen
    if frozen: stopSim() else: startSim(0.08)
    status = if frozen: "Layout frozen (Space to continue)" else: status
    invalidate()
  of 0x52, VK_F5:                                         # R
    sendCmd(Cmd(kind: ckRefresh))
  of 0x4E:                                                # N: how many nodes
    let steps = [150, 300, 500, 1000, 2500, 5000, 10000, 25000]
    var k = 0
    while k < steps.high and steps[k] <= nodeLimit: inc k
    nodeLimit = if steps[k] > nodeLimit: steps[k] else: steps[0]
    status = "Showing up to " & $nodeLimit & " entities…"
    sendCmd(Cmd(kind: ckLimit, value: nodeLimit))
    invalidate()
  of 0x47: setGlass(not glassOn)                          # G: glass on / off
  of VK_BACK: goBack()
  of VK_ESCAPE: select(-1)
  of VK_ADD, VK_OEM_PLUS: onWheel(120, plotRight() / 2, (winH + topH) / 2)
  of VK_SUBTRACT, VK_OEM_MINUS: onWheel(-120, plotRight() / 2, (winH + topH) / 2)
  else: discard

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    if simRunning:
      let now = getTime().toUnix
      var more = g.tick(now)
      if more and g.n < 600: more = g.tick(now)           # small graphs settle at twice the speed
      if autoFit and (g.ticks mod 6 == 0 or not more): fitView()
      elif followSel and (g.ticks mod 6 == 0 or not more): focusView()
      if not more: stopSim()
    let animating = stepAnim()
    paint()
    ValidateRect(h, nil)
    if (simRunning or animating) and not occluded: invalidate()
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    onSize(int(LOWORD(lp)), int(HIWORD(lp)))
    return 0
  of worker.WM_NEW_DATA:
    drainWorker()
    return 0
  of WM_TIMER:
    if wp == timerSave:
      KillTimer(h, timerSave)
      saveGlass(glassOn, userAlpha().float)
    elif wp == timerHour: invalidate()                        # edge weights keep decaying
    return 0
  of WM_MOUSEMOVE:
    mouseX = float32(loInt(cast[uint64](lp))) / scale
    mouseY = float32(hiInt(cast[uint64](lp))) / scale
    if not tracking:
      trackMouseLeave(h)
      tracking = true
    if (wp and MK_LBUTTON) != 0 and drag != dgNone:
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
        invalidate()
    else:
      let nh = if hitTest(mouseX, mouseY) >= 0: -1 else: nodeAt(mouseX, mouseY)
      if nh != hover or nh >= 0:
        hover = nh
        hoverId = if nh >= 0: g.info[nh].id else: -1
        invalidate()
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    if hover >= 0:
      hover = -1
      hoverId = -1
      invalidate()
    return 0
  of WM_LBUTTONDOWN:
    SetFocus(h)
    SetCapture(h)
    mouseX = float32(loInt(cast[uint64](lp))) / scale
    mouseY = float32(hiInt(cast[uint64](lp))) / scale
    downX = mouseX; downY = mouseY
    moved = false
    let hk = hitTest(mouseX, mouseY)
    if hk >= 0 or (selected >= 0 and mouseX > winW - panelW): drag = dgNone      # the panel is not the background
    else:
      let n = nodeAt(mouseX, mouseY)
      if n >= 0:
        drag = dgNode
        dragNode = n
        g.pinned[n] = true
      else: drag = dgPan
    return 0
  of WM_LBUTTONUP:
    ReleaseCapture()
    mouseX = float32(loInt(cast[uint64](lp))) / scale
    mouseY = float32(hiInt(cast[uint64](lp))) / scale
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
      let k = hitTest(mouseX, mouseY)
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
    invalidate()
    return 0
  of WM_LBUTTONDBLCLK:
    if nodeAt(float32(loInt(cast[uint64](lp))) / scale, float32(hiInt(cast[uint64](lp))) / scale) < 0:
      autoFit = true
      followSel = false
      fitView()
      invalidate()
    return 0
  of WM_MOUSEWHEEL:
    var pt = POINT(x: int32(loInt(cast[uint64](lp))), y: int32(hiInt(cast[uint64](lp))))
    ScreenToClient(h, addr pt)
    let wheelDelta = hiInt(uint64(wp))
    let keyState = int(uint64(wp) and 0xFFFF'u64)            # MK_CONTROL = 8
    if (keyState and 8) != 0: stepGlass(if wheelDelta > 0: 1 else: -1)
    else: onWheel(wheelDelta, float32(pt.x) / scale, float32(pt.y) / scale)
    return 0
  of WM_KEYDOWN:
    onKey(int(wp))
    return 0
  of WM_SYSKEYDOWN:                                         # Alt+Left: back
    if int(wp) == VK_LEFT:
      goBack()
      return 0
  of WM_XBUTTONUP:                                          # the "back" button of the mouse
    if HIWORD(wp) == XBUTTON1:
      goBack()
    return 1
  of WM_ACTIVATE:
    if LOWORD(wp) != WA_INACTIVE:
      occluded = false
      invalidate()                                            # the edges have decayed while the window was away
      if lastSnapshotAt > 0 and getTime().toUnix - lastSnapshotAt > StaleSnapshotSec:
        sendCmd(Cmd(kind: ckRefresh))
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    invalidate()
    return 0
  of WM_DPICHANGED:
    scale = float32(HIWORD(wp)) / 96
    let rc = cast[ptr RECT](lp)
    SetWindowPos(h, 0, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER or SWP_NOACTIVATE)
    if rt != nil: setDpi(rt, 96 * scale)
    invalidate()
    return 0
  of WM_DESTROY:
    saveGlass(glassOn, userAlpha().float)
    g.saveLayout(layoutPath())
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc initFonts() =
  fTitle = createTextFormat(dwF, "Segoe UI", 16, weightSemiBold, alignLeading, false)
  fHead = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignLeading, false)
  fBody = createTextFormat(dwF, "Segoe UI", 12.5, weightRegular, alignLeading)
  fSmall = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignLeading, false)
  fLabel = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignCenter, false)
  fLabelB = createTextFormat(dwF, "Segoe UI", 12.5, weightSemiBold, alignCenter, false)
  fRight = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignTrailing, false)

proc main() =
  stage("main entered")
  if existsEnv("ENTITYMESH_SIM_NODES"):
    try: simNodes = parseInt(getEnv("ENTITYMESH_SIM_NODES"))
    except ValueError: discard
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"EntityMeshWnd"
  RegisterClassExW(addr wc)
  hwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, wc.lpszClassName, L"EntityMesh", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1360, 860, 0, 0, wc.hInstance, nil)
  stage("window created")
  scale = float32(GetDpiForWindow(hwnd)) / 96
  SetWindowPos(hwnd, 0, 0, 0, int32(1360 * scale), int32(860 * scale), SWP_NOMOVE or SWP_NOZORDER)
  refreshTheme()
  let settings = loadSettings()
  glassOn = settings.glass
  glassAlpha = float32(settings.glassAlpha)
  ai = loadAi()
  discard enableBlurBehind(hwnd, glassOn)
  g.seed = loadLayout(layoutPath())
  startWorker(hwnd)                                         # opening the database overlaps with the graphics setup
  dwF = createDWriteFactory()
  stage("dwrite factory")
  if dwF == nil:
    MessageBoxW(0, "DirectWrite is not available.", "EntityMesh", MB_ICONERROR)
    return
  initFonts()
  stage("fonts")
  var rc: RECT
  GetClientRect(hwnd, addr rc)
  winW = float32(rc.right) / scale
  winH = float32(rc.bottom) / scale
  fitView(true)
  discard createTarget()
  stage("render target")
  SetTimer(hwnd, timerHour, 3_600_000, nil)
  ShowWindow(hwnd, SW_SHOWNORMAL)
  UpdateWindow(hwnd)
  stage("first paint done")

  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessageW(addr m)
  stopWorker()

main()
