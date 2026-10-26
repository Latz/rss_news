## EntityMesh - the news as a knowledge graph. Entities (organisations, people, places, technologies, laws) are the
## nodes, their relations (co-occurrence, cooperation, acquisition, criticism) the edges, laid out by a force-directed
## simulation. The articles come from the database FeedDaemon / EchoChamber fill; the worker thread analyses them.
##
## This module is the whole application minus the window: view, selection, history, painting and input handling. The
## window code of each platform (Windows/src/entitymesh.nim, Linux/src/entitymesh.nim) feeds the `app*` entry points
## below and provides `entitymesh/platform` (timers, redraw requests, the worker's wake-up) and `entitymesh/gfx`
## (drawing primitives). The window is event driven: while the layout is moving every frame asks for the next one
## (requestRedraw), once it has settled nothing is drawn and the process idles at 0% CPU.
import std/[math, strutils, unicode, times, os, algorithm, tables, sets]
import ./[timeline, clustering, listview, model, graph, worker, config, nav, uitypes, trace, pathfinding, overlay, hints]
import entitymesh/[platform, gfx, settingsdlg]        # per platform (Windows/src, Linux/src)

const
  panelW = 330'f32
  topH = 56'f32
  botH = 54'f32
  MinZoom = 0.03'f32
  MaxZoom = 12'f32
  TlReserve = 96'f32             # height the timeline strip takes at the bottom of the middle
  ListW = 270'f32                # the entity list of the default view
  RowH = 30'f32
  HlCardW = 330'f32               # the description card beside the panel
  HlFadeMs = 180'f32
  ImgW = HlCardW - 16            # the picture on the card
  ImgH = 140'f32
  PanelOutMs = 180'f32            # the panel content of the old entity fades out ...
  PanelInMs = 340'f32             # ... then the new one fades in
  EgoPulseAt = 360'f32            # the light pulses along the edges start this long after the change ...
  EgoPulseMs = 700'f32            # ... run this long, one after the other (EgoPulseGap apart)
  EgoPulseGap = 35'f32
  EgoMs = 600'f32               # the neighbourhood glides to its new place in this time
  FitNodes = 400                 # Home / the first view frame this many of the strongest nodes: all 25k would shrink the hubs to specks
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
  ClusterColors = 12               ## palette size: cluster c is drawn in colour clusterKey[c] mod ClusterColors
  ColorSlots = 4                   ## edge batches: one colour per relation kind, then one per cluster colour (plain co-occurrences inside a cluster)
  OutsideFocus = 0.55'f32         ## nodes and edges of other clusters while a cluster is in focus
  HullPadOuter = 16'f32            ## the soft bubble behind a cluster: two translucent layers, this much / half as much around the discs
  HullPadInner = 7'f32
  PathDim = 0.15'f32               ## nodes, edges, labels and bubbles off the found path
  PulseMs = 6000'i64               ## light pulses run along a new path for this long, then it stays still (0% CPU again)

type
  Theme = object
    bg, panel, panelBorder, text, dim, faint, accent, tipBg, tipBorder: Color
    node: array[EntityType, Color]
    rel: array[RelKind, Color]
    cluster: array[ClusterColors, Color]
    path: Color
    fresh: Color                   ## the mark of what is new since the window was last closed
  P2 = tuple[x, y: float32]

  HitKind = enum hkNode, hkUrl, hkType, hkRel, hkSearch, hkClear, hkHelp, hkPreset, hkLimit, hkBack, hkCrumb, hkGear, hkTheme, hkOrder, hkNew,
             hkStar, hkWatch, hkWatchItem, hkLinks, hkLinkItem, hkMerges, hkMergeYes, hkMergeNo,
             hkTypeEdit, hkSetType, hkBlock, hkUnblock
  Hit = object
    r: Box
    kind: HitKind
    idx: int
    url: string

  Drag = enum dgNone, dgPan, dgNode, dgTime

  EgoItem = tuple[id: int64, x, y, r: float32, kind: EntityType, name: string, right: bool, rk: RelKind, s: float32,
                  isCenter: bool, dy: float32]    ## one thing of the neighbourhood as it was drawn (for the transition to the next one)

let
  darkTheme = Theme(bg: rgb(0x14161B), panel: rgb(0x1B1E25, 0.97), panelBorder: rgb(0x2E3340), text: rgb(0xEEF0F5),
    dim: rgb(0x9BA4B5), faint: rgb(0x687083), accent: rgb(0xFFFFFF), tipBg: rgb(0x242831, 0.97), tipBorder: rgb(0x3A4150),
    node: [rgb(0x6EA8FE), rgb(0xF28B82), rgb(0x81C995), rgb(0xFDD663), rgb(0xC58AF9), rgb(0xB8C4D6)],
    rel: [rgb(0x8A94A8), rgb(0x5ED1B8), rgb(0xFFA66B), rgb(0xFF6B6B), rgb(0x7F9BC4)],
    cluster: [rgb(0x4FC3F7), rgb(0xFF8A65), rgb(0xBA68C8), rgb(0x81C784), rgb(0xFFD54F), rgb(0xF06292), rgb(0x4DB6AC),
              rgb(0x7986CB), rgb(0xAED581), rgb(0xE57373), rgb(0xA1887F), rgb(0xB0BEC5)],
    path: rgb(0x22E6FF), fresh: rgb(0xF2C14E))
  lightTheme = Theme(bg: rgb(0xF3F4F7), panel: rgb(0xFFFFFF, 0.98), panelBorder: rgb(0xD5D9E2), text: rgb(0x1B1E25),
    dim: rgb(0x4A5163), faint: rgb(0x8A92A3), accent: rgb(0x000000), tipBg: rgb(0xFFFFFF, 0.98), tipBorder: rgb(0xC9CEDA),
    node: [rgb(0x2F6FE0), rgb(0xD93025), rgb(0x188038), rgb(0xB06000), rgb(0x8430CE), rgb(0x5B6B82)],
    rel: [rgb(0x6B7385), rgb(0x0E8F74), rgb(0xD9600B), rgb(0xD0312D), rgb(0x4F6E9C)],
    cluster: [rgb(0x0288D1), rgb(0xE64A19), rgb(0x8E24AA), rgb(0x388E3C), rgb(0xF9A825), rgb(0xD81B60), rgb(0x00897B),
              rgb(0x3949AB), rgb(0x689F38), rgb(0xC62828), rgb(0x6D4C41), rgb(0x546E7A)],
    path: rgb(0x00A3BF), fresh: rgb(0xC98A00))

const relLabels: array[RelKind, string] = ["co-occurrence", "cooperation", "acquisition", "criticism", "writes about"]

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
  typeOn: array[EntityType, bool] = [true, true, false, false, false, false]   # default: only ORG + PERSON (keys 1-6)
  relOn: array[RelKind, bool] = [false, true, true, true, true]              # default: only the relations that say something
  egoMax = 14                        # neighbours shown around the selected entity (the stepper top right)
  density = 0.6'f32                  # label budget factor (key L)
  showDetail = false                 # the satellites (nodes beyond the simulated core) are shown (key D)
  edgeTheta = PruneTheta             # edges below this weight are not drawn (key E)
  minMentions = 2'i32                # entities mentioned fewer times are hidden (key M)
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
  isDark = true                      # the theme in effect
  sysDark = true                     # what the system prefers
  themeMode = 0                      # the user's choice: 0 automatic (follow the system), 1 light, 2 dark (key T, settings)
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
  clustersOn = true                  # topic clusters: bubbles, rims, tinted edges (key C)
  clusterSel = -1                    # a cluster picked by a click on its bubble: the other clusters are dimmed
  clusterSelKey = -1'i64             # ... remembered by the key of the cluster, survives a new snapshot
  hoverCluster = -1                  # the cluster whose bubble is under the mouse (no node there)
  hullOf: seq[seq[float32]]          # per cluster: the inner bubble polygon of the last frame (x,y pairs; empty = not drawn)
  egoMode = true                     # default view: entity list + the neighbourhood of the selected one (key V: the full graph)
  listTop = 0                        # first visible row of the entity list
  panelE = 0'f32                     # the side panel slides in / out: 0 = hidden, 1 = fully open
  panelHold = -1                     # the entity the panel shows while it slides out
  panelFadeStart = 0'i64             # a new selection: the old content fades out (panelOutSel), then the new one fades in
  panelOutSel = -1
  panelOutDetail: UiMsg
  imgPath: Table[string, string]     # lead images by url: "?" asked for, "" not available, else the file in the cache
  imgFadeStart: Table[string, int64] # when a loaded image was first drawn (it fades in)
  imgFading = false                  # an image is fading in: the next frame is wanted
  hoverHit = -1                      # what is under the mouse (kind and index): a change repaints (hover highlights)
  hlUrl = ""                         # the headline of the side panel under the mouse (its description is shown beside the panel)
  hlStart = 0'i64
  tlDays = 30                        # day columns of the timeline (the feeds' age limit, at most 60)
  tlRange = TimeRange(ageMin: 0, ageMax: 29)   # the period of the headlines shown (set to everything at start)
  tlShMin, tlShMax = 0'f32           # the range ends as drawn (they glide to tlRange)
  tlMode = dmNew                     # what the mouse is dragging on the timeline ...
  tlAnchor = 0                       # ... the age under the press ...
  tlR0: TimeRange                    # ... and the range at that moment
  helpOn = false                     # the help window (F1, H or the ? button)
  helpE = 0'f32                      # its fade: 0 hidden, 1 shown
  searchOn = false                   # the search field of the list has the keyboard (click or '/')
  searchText = ""
  searchFirst = -1                   # the first entity of the filtered list (Enter selects it)
  listRows: seq[int32]               # cache of the list: the rows (filters + search), rebuilt only when they change
  listMax = 1'i32                    # the most mentions among the shown entities (bar scale)
  listQ = ""                         # the search text listRows was built for
  listDirty = true                   # set by rebuildShown (new snapshot or filter)
  listHidden = false                 # nothing found, but a filter hides a match
  listFit = 1                        # rows that fit in the list (PgUp/PgDn step)
  idIndex: Table[int64, int32]       # entity id -> node index of the current snapshot
  nameLow: seq[string]               # per node: the lower-case name (search)
  listOrder = loRank                 # the list by strength or by rise (A)
  newSince = 0'i64                   # settings.seenUntil: entities / edges seen first after it are new (0 = none)
  newOnly = false                    # the list shows only the new entities
  newCount = 0                       # how many shown entities are new
  listShown: seq[bool]               # shown, narrowed to the new ones while newOnly
  watched: HashSet[int64]            # the starred entities (W, the star in the panel)
  watchEvents: seq[WatchEvent]       # their newest typed relations, newest first (umWatch)
  watchSeenRow = 0'i64               # events above this row have not been looked at
  watchKnown = false                 # the first umWatch has come (later ones may call for attention)
  watchOn = false                    # the list of watch events is open (the star top right)
  novel: seq[int32]                  # edges between big entities that are new in the last 48 h (hints.novelLinks)
  linksOn = false                    # their list is open (✦)
  merges: seq[MergeHint]             # probable duplicates of the snapshot (worker: hints.mergeHints)
  mergesOn = false                   # their list is open (⇄)
  typeEditOn = false                 # the panel shows the type chips to correct the selected entity's type
  blockedIds: seq[int64]             # entities the user said are none (snapshot) ...
  blockedNames: seq[string]          # ... and their names: the search offers to show them again
  hiddenNow: HashSet[int64]          # hidden in this session before the next snapshot confirms it
  egoSelId = -1'i64                  # the entity the neighbourhood was last laid out for ...
  egoStart = 0'i64                   # ... when the transition to it began (ms)
  egoPrev: seq[EgoItem]              # what was drawn in the last frame ...
  egoFrom: seq[EgoItem]              # ... and in the last frame before the transition
  egoAnimating = false
  listSel = -2                       # the selection the list was last scrolled to
  collapseOn = true                  # zoomed out, a topic is one big node (key K); a click opens it
  fitZoom = 1'f32                    # the zoom of the last fit: the collapsed overview ends a bit beyond it
  blobs: seq[tuple[c: int, x, y, r: float32, n: int]]   # the collapsed topics of the last frame (screen coordinates)
  links: seq[ClusterLink]            # the edges between topics, summed (cached until the nodes or filters change)
  linksDirty = true
  hullPts, hullTmp, hullRing: seq[P2]   # scratch for the hulls
  clusterStart, clusterFill, clusterNodes: seq[int32]   # per frame: the drawn nodes grouped by cluster (counting sort)
  pf: PathFinder                     # bridge search: Ctrl+click on a second node shows the strongest chain from the selected one
  pathOn = false
  pathEndA, pathEndB = -1'i64        # the two entities asked for (they survive a new snapshot)
  pathIds: seq[int64]                # entities along the chain, source first
  pathNodes, pathEdgeIdx: seq[int32] # the same as node / edge indices of the current snapshot
  onPath: seq[bool]                  # per node / per edge: part of the chain (built once per search, read by the frame)
  pathEdgeMask: seq[bool]
  pathStart = 0'i64                  # nowMs() of the search: the pulses run PulseMs from here
  chainHops: seq[Headline]           # the worker's answer: per hop the article joining the two entities
  chainCounts: seq[int32]
  chainLoaded = false
  chainTitle, chainSub = ""          # header of the chain panel, built with the path
  chain: seq[Card]                  # the story chain laid out (overlay.nim), built once when the answer arrives
  edgeCand: seq[(float32, int32)]               # per frame: the edges between two labelled nodes, strongest first
  hot = 2'f32                        # heat from which a node glows: the top tenth only
  navStack: NavStack
  overview: NavState                 # the view the user had before the first click (restored by Esc / "back" to the overview)
  hasOverview = false
  paintCount, paintTicks: int64

proc withAlpha(color: Color, alpha: float32): Color = Color(r: color.r, g: color.g, b: color.b, a: alpha)

proc ago(timestamp: int64): string =
  let seconds = max(0'i64, getTime().toUnix - timestamp)
  if seconds < 90: "just now"
  elif seconds < 3600: $(seconds div 60) & " min ago"
  elif seconds < 86400: $(seconds div 3600) & " h ago"
  else: $(seconds div 86400) & " d ago"

proc eventText(event: WatchEvent): string =
  let verb = case event.kind
    of rkCoop: " cooperates with "
    of rkAcq: " acquires "
    of rkCrit: " criticises "
    of rkWrote: " writes about "
    else: " – "
  event.aName & verb & event.bName

proc unseenEvents(): int =
  for event in watchEvents:
    if event.row > watchSeenRow: inc result

proc approxW(text: string, size: float32): float32 = float32(text.runeLen) * size * 0.56'f32

proc clip(text: string, maxRunes: int): string =
  if text.runeLen <= maxRunes: text else: text.runeSubStr(0, maxRunes - 1) & "…"

proc headlinesInRange(now: int64): int =
  ## How many of the selected entity's headlines fall into the period of the timeline.
  for headline in detail.headlines:
    if inRange(headline.publishedAt, now, tlRange): inc result

# ---- view -----------------------------------------------------------------------------------------------------------
proc sx(wx: float32): float32 = panX + wx * zoom
proc sy(wy: float32): float32 = panY + wy * zoom
proc wxOf(x: float32): float32 = (x - panX) / zoom
proc wyOf(y: float32): float32 = (y - panY) / zoom

proc updateRadii() =
  ## Node discs have a screen size that grows slower than the zoom; the graph keeps them in world units for picking.
  g.setRadii(zoom)

proc plotRight(): float32 = winW - (if selected >= 0: panelW else: 0'f32)
proc plotRightNow(): float32 = winW - panelW * panelE   ## follows the sliding panel (for the list view's layout)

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
  fitZoom = tZoom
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

proc isNew(i: int): bool =
  ## First seen after the window was last closed.
  newSince > 0 and g.info[i].firstSeen > newSince

proc edgeIsNew(edge: EdgeInfo): bool = newSince > 0 and edge.first > newSince

proc rebuildShown() =
  linksDirty = true
  listDirty = true
  shown.setLen(g.n)
  newCount = 0
  for i in 0 ..< g.n:
    shown[i] = typeOn[g.info[i].kind] and g.info[i].mentions >= minMentions and g.info[i].id notin hiddenNow
    if shown[i] and isNew(i): inc newCount
  if newCount == 0: newOnly = false

proc startSim(heat = 0'f32) =
  ## The simulation advances inside appRender: a frame is paced by the display, and while the layout sleeps no frame
  ## is requested (the window idles).
  if frozen or g.n == 0 or egoMode: return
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

proc applyTheme() =
  isDark = themeMode == 2 or (themeMode == 0 and sysDark)
  theme = if isDark: darkTheme else: lightTheme
  setTitleDark(isDark)
  requestRedraw()

proc appSetDark*(dark: bool) =
  ## The platform reports what the system prefers; with the choice "automatic" the window follows it.
  sysDark = dark
  applyTheme()

proc setThemeMode(mode: int) =
  themeMode = ((mode mod 3) + 3) mod 3
  applyTheme()
  saveTheme(themeMode)
  status = (case themeMode
            of 1: "Theme: light"
            of 2: "Theme: dark"
            else: "Theme: automatic (system: " & (if sysDark: "dark" else: "light") & ")") & "  (T)"

# ---- selection ------------------------------------------------------------------------------------------------------
proc clearPath() =
  pathOn = false
  pathEndA = -1; pathEndB = -1
  pathIds.setLen(0); pathNodes.setLen(0); pathEdgeIdx.setLen(0)
  chainHops.setLen(0); chainCounts.setLen(0); chain.setLen(0)
  chainLoaded = false

proc focusView() =
  ## Target view: the selected node with its (visible) neighbours, as large as fits beside the panel; with a path
  ## the whole chain.
  if selected < 0 or selected >= g.n: return
  if pathOn and pathNodes.len > 1:
    var px0 = g.x[pathNodes[0]]
    var px1 = px0
    var py0 = g.y[pathNodes[0]]
    var py1 = py0
    var ppad = 0'f32
    for i32 in pathNodes:
      let i = int(i32)
      px0 = min(px0, g.x[i]); px1 = max(px1, g.x[i])
      py0 = min(py0, g.y[i]); py1 = max(py1, g.y[i])
      ppad = max(ppad, g.radius[i])
    let areaWidth = max(100'f32, plotRight() - 120)
    let areaHeight = max(100'f32, winH - topH - botH - 80)
    tZoom = clamp(min(areaWidth / max(px1 - px0 + 2 * ppad, 150'f32), areaHeight / max(py1 - py0 + 2 * ppad, 150'f32)), MinZoom, 3'f32)
    tPanX = 60 + areaWidth / 2 - (px0 + px1) / 2 * tZoom
    tPanY = topH + 40 + areaHeight / 2 - (py0 + py1) / 2 * tZoom
    animView = true
    return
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
  clearPath()                                          # any other selection ends the bridge search
  typeEditOn = false
  if i >= 0:
    panelFadeStart = nowMs()
    if selected >= 0 and i != selected and selected < g.n:
      panelOutSel = selected                           # kept for the fade-out
      panelOutDetail = detail
    else: panelOutSel = -1
  selected = i
  selectedId = if i >= 0: g.info[i].id else: -1
  detail = UiMsg(kind: umStatus)
  if i >= 0: sendCmd(Cmd(kind: ckDetail, entityId: selectedId))

proc applyState(navState: NavState) =
  ## Brings a recorded view back; the frames glide there.
  autoFit = navState.autoFit
  followSel = navState.follow and selected >= 0
  if autoFit: fitView()
  elif followSel: focusView()
  else:
    tZoom = navState.zoom; tPanX = navState.panX; tPanY = navState.panY
    animView = true

proc overviewMode(): bool =
  ## Zoomed out without a selection, chain or topic focus: every topic is drawn as one node (see drawCollapsed).
  collapseOn and clustersOn and g.clusterKey.len > 0 and selected < 0 and not pathOn and clusterSel < 0 and
    zoom < fitZoom * 1.7'f32

proc zoomToCluster(cluster: int) =
  ## Target view: the members of topic c, as large as fits.
  var x0, y0 = 1e30'f32
  var x1, y1 = -1e30'f32
  for i in 0 ..< g.n:
    if g.cluster[i] == int32(cluster) and shown[i]:
      x0 = min(x0, g.x[i]); x1 = max(x1, g.x[i])
      y0 = min(y0, g.y[i]); y1 = max(y1, g.y[i])
  if x1 < x0: return
  let availW = max(100'f32, plotRight() - 80)
  let availH = max(100'f32, winH - topH - botH - 40)
  tZoom = clamp(min(availW / max(x1 - x0, 60'f32), availH / max(y1 - y0, 60'f32)), MinZoom, 2.5'f32)
  tPanX = 40 + availW / 2 - (x0 + x1) / 2 * tZoom
  tPanY = topH + 20 + availH / 2 - (y0 + y1) / 2 * tZoom
  autoFit = false
  followSel = false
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

proc rebuildChain() =
  var names: seq[string]
  var ages: seq[string]
  for i32 in pathNodes: names.add clip(g.info[i32].name, 22)
  for h in chainHops: ages.add(if h.title.len > 0: ago(h.publishedAt) else: "")
  chain = layoutChain(names, chainHops, chainCounts, ages, panelW)

proc computePath(fromNode, toNode: int, fresh: bool) =
  ## Bridge search from node a to node b on the current snapshot. fresh: a new search by the user (pulses start, the
  ## articles are asked for); otherwise the old chain is only re-routed (new snapshot, type filter) and asked for again
  ## only if it changed.
  let res = pf.find(g.n, g.adjStart, g.adjEdge, g.adjOther, g.edges,
                    decay(float64(getTime().toUnix - g.asOf)), fromNode, toNode, shown)
  if res.nodes.len == 0:
    clearPath()
    status = "No connection between " & g.info[fromNode].name & " and " & g.info[toNode].name & " in the shown graph"
    requestRedraw()
    return
  var ids: seq[int64]
  for i32 in res.nodes: ids.add g.info[i32].id
  let changed = ids != pathIds
  pathOn = true
  pathEndA = g.info[fromNode].id; pathEndB = g.info[toNode].id
  pathNodes = res.nodes
  pathEdgeIdx = res.edges
  onPath.setLen(0); onPath.setLen(g.n)
  pathEdgeMask.setLen(0); pathEdgeMask.setLen(g.edges.len)
  for i32 in res.nodes: onPath[i32] = true
  for e32 in res.edges: pathEdgeMask[e32] = true
  pathIds = ids
  chainTitle = clip(g.info[fromNode].name, 16) & "  →  " & clip(g.info[toNode].name, 16)
  chainSub = $res.edges.len & (if res.edges.len == 1: " hop" else: " hops") & " · strongest chain · click a card to read"
  if fresh or changed:
    chainHops.setLen(0); chainCounts.setLen(0); chain.setLen(0)
    chainLoaded = false
    sendCmd(Cmd(kind: ckPath, ids: ids))
  elif chainLoaded: rebuildChain()
  if fresh:
    pathStart = nowMs()
    status = "Strongest chain from " & g.info[fromNode].name & " to " & g.info[toNode].name & ": " & $res.edges.len & " hops"
    autoFit = false
    followSel = true
    focusView()
  requestRedraw()

proc reroutePath() =
  ## The graph changed under an active path: find it again by its end points.
  if not pathOn: return
  var ia, ib = -1
  for i in 0 ..< g.n:
    if g.info[i].id == pathEndA: ia = i
    elif g.info[i].id == pathEndB: ib = i
  if ia < 0 or ib < 0 or ia != selected or not shown[ib]: clearPath()
  else: computePath(ia, ib, false)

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
  let crumbs = navStack.crumbs()
  if k < 0 or k >= crumbs.len: return
  let (id, pos) = crumbs[k]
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
proc saveViewNow() =
  ## The chips and the list order are kept in settings.json and come back on the next start.
  var types, rels: seq[string]
  for entityType in EntityType:
    if typeOn[entityType]: types.add typeNames[entityType]
  for k in RelKind:
    if relOn[k]: rels.add relNames[k]
  saveView(types, rels, listOrder == loRise)

proc setListOrder(order: ListOrder) =
  ## The entity list by strength or by how much the entities are rising (only in the list view; a search ranks by name).
  if order == listOrder: return
  listOrder = order
  listDirty = true
  listTop = 0
  saveViewNow()
  status = if order == loRise: "List: rising in the last 48 h (A)" else: "List: strongest entities (A)"
  requestRedraw()

proc drawT(text: string, font: FontId, x, y, w, h: float32, color: Color) =
  drawText(text, font, rect(x, y, w, h), color)

proc chip(x, y: float32, label: string, color: Color, on: bool, kind: HitKind, idx: int): float32 =
  ## A legend chip; returns its width.
  let w = approxW(label, 11) + 30
  fill(rect(x, y, w, 22), 11, withAlpha(theme.dim, if on: 0.16 else: 0.06))
  fillCircle(x + 12, y + 11, 4.5, if on: color else: withAlpha(theme.faint, 0.5))
  drawT(label, fSmall, x + 22, y + 3, w, 16, if on: theme.text else: theme.faint)
  hits.add Hit(r: rect(x, y, w, 22), kind: kind, idx: idx)
  w

proc drawArrow(x0, y0, x1, y1, tipGap, alpha: float32, color: Color) =
  ## Arrow head at (x1, y1) pointing away from (x0, y0), `tipGap` short of the centre.
  let dx = x1 - x0
  let dy = y1 - y0
  let distance = sqrt(dx * dx + dy * dy)
  if distance < tipGap + 6: return
  let ux = dx / distance
  let uy = dy / distance
  let tx = x1 - ux * tipGap
  let ty = y1 - uy * tipGap
  for s in [-1'f32, 1]:
    let wingAngle = s * 0.45'f32
    let ca = cos(wingAngle)
    let sa = sin(wingAngle)
    line(tx, ty, tx - (ux * ca - uy * sa) * 8, ty - (uy * ca + ux * sa) * 8, 1.5, withAlpha(color, alpha))

proc drawGear() =
  ## The settings button, bottom right: a cog made of a ring and eight teeth.
  const sz = 32'f32
  let x = winW - 16 - sz
  let y = winH - 44
  let cx = x + sz / 2
  let cy = y + sz / 2
  let over = mouseX >= x and mouseX <= x + sz and mouseY >= y and mouseY <= y + sz
  if over: fill(rect(x, y, sz, sz), 8, withAlpha(theme.dim, 0.18))
  let color = if over: theme.text else: theme.dim
  for k in 0 ..< 8:
    let spokeAngle = float32(k) * PI.float32 / 4
    line(cx + cos(spokeAngle) * 6.5, cy + sin(spokeAngle) * 6.5, cx + cos(spokeAngle) * 10, cy + sin(spokeAngle) * 10, 3, color)
  strokeCircle(cx, cy, 6.5, 2.4, color)
  hits.add Hit(r: rect(x, y, sz, sz), kind: hkGear)

const nodeSteps = [150, 300, 500, 1000, 2500, 5000, 10000, 25000]

proc setNodeLimit(limit: int) =
  ## How many entities the worker puts into a snapshot (the list and the graph show these).
  if limit == nodeLimit: return
  nodeLimit = limit
  status = "Showing up to " & $nodeLimit & " entities…"
  sendCmd(Cmd(kind: ckLimit, value: nodeLimit))
  requestRedraw()

proc stepNodeLimit(dir: int) =
  ## One step more (dir > 0) or fewer (dir < 0) from the steps 150 .. 25000; stops at the ends.
  var i = 0
  if dir > 0:
    while i < nodeSteps.high and nodeSteps[i] <= nodeLimit: inc i
  else:
    i = nodeSteps.high
    while i > 0 and nodeSteps[i] >= nodeLimit: dec i
  setNodeLimit(nodeSteps[i])

const
  egoSteps = [4, 6, 8, 10, 14, 20, 26, 32]
  densitySteps = [0.2'f32, 0.35, 0.6, 1.0, 1.6, 2.4, 4.0]

proc shownNodes(): int =
  ## The number the stepper shows: the neighbours around the selected entity; in the full graph the labelled nodes (at this zoom).
  if egoMode: egoMax else: int(density * float32(36 + int(zoom * 40)))

proc stepShown(dir: int) =
  ## Fewer (dir < 0) or more (dir > 0) nodes on screen. The list view takes another step of neighbours, the full graph another
  ## label density. The neighbourhood glides to its new set (new ones ride out, old ones retract).
  if egoMode:
    var i = 0
    if dir > 0:
      while i < egoSteps.high and egoSteps[i] <= egoMax: inc i
    else:
      i = egoSteps.high
      while i > 0 and egoSteps[i] >= egoMax: dec i
    if egoSteps[i] != egoMax:
      egoMax = egoSteps[i]
      egoFrom = egoPrev
      egoStart = nowMs()
      status = "Showing up to " & $egoMax & " neighbours"
  else:
    var i = 0
    if dir > 0:
      while i < densitySteps.high and densitySteps[i] <= density + 0.001: inc i
    else:
      i = densitySteps.high
      while i > 0 and densitySteps[i] >= density - 0.001: dec i
    density = densitySteps[i]
    status = "Label density " & formatFloat(density, ffDecimal, 2)
  requestRedraw()

proc limitGeometry(): Box =
  rect(winW - 214 - (if selected >= 0: panelW else: 0'f32), 12, 196, 26)

proc drawLimitStepper() =
  ## Top right: "nodes  -  14  +": how many nodes are on screen; click the buttons or turn the wheel over it.
  let limits = limitGeometry()
  fill(limits, 13, withAlpha(theme.dim, 0.09'f32))
  drawT("nodes", fSmall, limits.left + 12, limits.top + 5, 56, 16, theme.faint)
  for k in 0 .. 1:
    let bx = if k == 0: limits.left + 72 else: limits.right - 28
    let ok = if egoMode: (if k == 0: egoMax > egoSteps[0] else: egoMax < egoSteps[egoSteps.high])
             else: (if k == 0: density > densitySteps[0] + 0.001 else: density < densitySteps[densitySteps.high] - 0.001)
    let over = ok and mouseX >= bx and mouseX <= bx + 24 and mouseY >= limits.top and mouseY <= limits.bottom
    if over: fill(rect(bx, limits.top + 2, 24, 22), 11, withAlpha(theme.dim, 0.22'f32))
    drawText(if k == 0: "−" else: "+", fLabelB, rect(bx, limits.top + 4, 24, 18), if ok: theme.text else: withAlpha(theme.faint, 0.5'f32))
    if ok: hits.add Hit(r: rect(bx, limits.top, 24, limits.bottom - limits.top), kind: hkLimit, idx: k)
  drawText($shownNodes(), fLabelB, rect(limits.left + 96, limits.top + 4, 72, 18), theme.text)

proc closeDrops() =
  watchOn = false; linksOn = false; mergesOn = false

proc dropBox(anchor: Box, w: float32, rows: int, rowH: float32): Box =
  ## The open list under a badge of the header (right-aligned to it, inside the window).
  let h = 34'f32 + (if rows == 0: 24'f32 else: rowH * float32(rows))
  let x = max(8'f32, anchor.right - w)
  rect(x, anchor.bottom + 6, w, h)

proc drawDropFrame(box: Box, title, empty: string, rows: int) =
  fill(box, 12, theme.tipBg)
  stroke(box, 12, 1, theme.tipBorder)
  drawT(title, fSmall, box.left + 14, box.top + 10, box.right - box.left - 28, 16, theme.faint)
  if rows == 0: drawT(empty, fSmall, box.left + 14, box.top + 30, box.right - box.left - 28, 16, theme.dim)

proc shownLinks(): seq[int32] =
  ## The new links between big entities whose both ends are shown (type chips).
  for ei in novel:
    let edge = g.edges[ei]
    if int(edge.a) < shown.len and int(edge.b) < shown.len and shown[edge.a] and shown[edge.b]: result.add ei

proc drawBadges() =
  ## Top right, left of the node stepper, right to left: the watch list (a star with the number of unseen events),
  ## new links between big entities (✦), probable duplicates (⇄). A click opens the list below the badge.
  var right = limitGeometry().left - 8
  let r0 = limitGeometry()
  proc badge(label: string, hot, open: bool, kind: HitKind): Box =
    let w = approxW(label, 12) + 24
    result = rect(right - w, r0.top, w, r0.bottom - r0.top)
    right = result.left - 8
    fill(result, 13, if hot: withAlpha(theme.fresh, 0.22'f32) elif open: withAlpha(theme.dim, 0.20'f32)
                     else: withAlpha(theme.dim, 0.09'f32))
    drawText(label, fLabelB, rect(result.left, result.top + 4, result.right - result.left, 18),
             if hot or open: theme.text else: theme.faint)
    hits.add Hit(r: result, kind: kind)
  var watchB, linksB, mergesB: Box
  let unseen = unseenEvents()
  let hasWatch = watched.len > 0 or watchEvents.len > 0
  if hasWatch: watchB = badge(if unseen > 0: "★ " & $unseen else: "★", unseen > 0, watchOn, hkWatch)
  let links = shownLinks()
  if links.len > 0: linksB = badge("✦ " & $links.len, false, linksOn, hkLinks)
  if merges.len > 0: mergesB = badge("⇄ " & $merges.len, false, mergesOn, hkMerges)
  const rowH = 44'f32
  if watchOn and hasWatch:
    let rows = min(watchEvents.len, 10)
    let box = dropBox(watchB, 380, rows, rowH)
    drawDropFrame(box, "WATCHED · " & $watched.len & (if watched.len == 1: " entity" else: " entities"),
                  "nothing new yet: cooperations, takeovers and criticism show up here", rows)
    for k in 0 ..< rows:
      let event = watchEvents[k]
      let ry = box.top + 30 + rowH * float32(k)
      let bounds = rect(box.left + 4, ry, box.right - box.left - 8, rowH - 2)
      let over = mouseX >= bounds.left and mouseX <= bounds.right and mouseY >= bounds.top and mouseY <= bounds.bottom
      if over: fill(bounds, 8, withAlpha(theme.dim, 0.12'f32))
      fillCircle(box.left + 16, ry + 11, 3.5, theme.rel[event.kind])
      drawT(clip(eventText(event), 46), fBody, box.left + 26, ry + 2, 340, 18, if event.row > watchSeenRow: theme.text else: theme.dim)
      drawT(clip(event.title, 52) & " · " & ago(event.publishedAt), fSmall, box.left + 26, ry + 21, 340, 16, theme.faint)
      hits.add Hit(r: bounds, kind: hkWatchItem, url: event.url)
  if linksOn and links.len > 0:
    let rows = min(links.len, 10)
    let box = dropBox(linksB, 380, rows, rowH)
    drawDropFrame(box, "NEW LINKS · named together for the first time in 48 h", "", rows)
    for k in 0 ..< rows:
      let event = g.edges[links[k]]
      let ry = box.top + 30 + rowH * float32(k)
      let bounds = rect(box.left + 4, ry, box.right - box.left - 8, rowH - 2)
      let over = mouseX >= bounds.left and mouseX <= bounds.right and mouseY >= bounds.top and mouseY <= bounds.bottom
      if over: fill(bounds, 8, withAlpha(theme.dim, 0.12'f32))
      fillCircle(box.left + 16, ry + 11, 3.5, theme.node[g.info[event.a].kind])
      let fromName = clip(g.info[event.a].name, 20)
      drawT(fromName, fBody, box.left + 26, ry + 2, 170, 18, theme.text)
      let ax = box.left + 26 + approxW(fromName, 13) + 8
      drawT("–", fBody, ax, ry + 2, 14, 18, theme.faint)
      fillCircle(ax + 20, ry + 11, 3.5, theme.node[g.info[event.b].kind])
      drawT(clip(g.info[event.b].name, 20), fBody, ax + 28, ry + 2, 170, 18, theme.text)
      drawT(relLabels[event.kind] & " · first " & ago(event.first), fSmall, box.left + 26, ry + 21, 340, 16, theme.faint)
      hits.add Hit(r: bounds, kind: hkLinkItem, idx: int(links[k]))
  if mergesOn and merges.len > 0:
    let rows = min(merges.len, 10)
    let box = dropBox(mergesB, 400, rows, rowH)
    drawDropFrame(box, "PROBABLY THE SAME · merging cannot be undone", "", rows)
    for k in 0 ..< rows:
      let merge = merges[k]
      let ry = box.top + 30 + rowH * float32(k)
      drawT(clip(merge.dropName, 20) & "  →  " & clip(merge.keepName, 22), fBody, box.left + 14, ry + 2, 270, 18, theme.text)
      let why = case merge.reason
        of "surname": "a lone surname of this person"
        of "genitive": "an -s form of this name (genitive or plural)"
        else: "the same name, spelt differently"
      drawT(why, fSmall, box.left + 14, ry + 21, 260, 16, theme.faint)
      for (label, kind, bx) in [("merge", hkMergeYes, box.right - 118), ("no", hkMergeNo, box.right - 52)]:
        let buttonRect = rect(bx, ry + 6, (if kind == hkMergeYes: 58'f32 else: 40'f32), 24)
        let over = mouseX >= buttonRect.left and mouseX <= buttonRect.right and mouseY >= buttonRect.top and mouseY <= buttonRect.bottom
        fill(buttonRect, 12, withAlpha(if kind == hkMergeYes: theme.fresh else: theme.dim, if over: 0.35'f32 else: 0.16'f32))
        drawText(label, fLabel, rect(buttonRect.left, buttonRect.top + 5, buttonRect.right - buttonRect.left, 16), theme.text)
        hits.add Hit(r: buttonRect, kind: kind, idx: k)

proc answerMerge(k: int, yes: bool) =
  ## The user's verdict on merge hint k (the list in the ⇄ badge, or the line in the panel).
  if k < 0 or k >= merges.len: return
  let merge = merges[k]
  sendCmd(Cmd(kind: if yes: ckMerge else: ckMergeNo, ids: @[merge.keep, merge.drop]))
  status = if yes: "Merging " & merge.dropName & " into " & merge.keepName & "…" else: merge.dropName & " and " & merge.keepName & " stay apart"
  merges.delete(k)                                        # gone at once; the next snapshot agrees
  if merges.len == 0: mergesOn = false
  requestRedraw()

proc toggleWatch(i: int) =
  if i < 0 or i >= g.n: return
  let id = g.info[i].id
  let on = id notin watched
  if on: watched.incl id else: watched.excl id
  sendCmd(Cmd(kind: ckWatch, entityId: id, value: ord(on)))
  status = (if on: "Watching " else: "No longer watching ") & g.info[i].name & " (W)"
  requestRedraw()

proc openWatch(on: bool) =
  closeDrops()
  watchOn = on
  if on and watchEvents.len > 0 and watchEvents[0].row > watchSeenRow:
    watchSeenRow = watchEvents[0].row                      # the row marks stay until the list is closed
    sendCmd(Cmd(kind: ckWatchSeen))
  requestRedraw()

proc drawHelpButton() =
  ## The round ? button left of the settings cog.
  const sz = 32'f32
  let x = winW - 16 - sz - 6 - sz
  let y = winH - 44
  let over = mouseX >= x and mouseX <= x + sz and mouseY >= y and mouseY <= y + sz
  if over: fill(rect(x, y, sz, sz), 8, withAlpha(theme.dim, 0.18))
  strokeCircle(x + sz / 2, y + sz / 2, 10, 1.8, if over: theme.text else: theme.dim)
  drawText("?", fLabelB, rect(x, y + 6, sz, 20), if over: theme.text else: theme.dim)
  hits.add Hit(r: rect(x, y, sz, sz), kind: hkHelp)

proc drawThemeButton() =
  ## The theme button left of the ? button (T does the same): automatic / light / dark.
  const sz = 32'f32
  let x = winW - 16 - sz - 6 - sz - 6 - sz
  let y = winH - 44
  let over = mouseX >= x and mouseX <= x + sz and mouseY >= y and mouseY <= y + sz
  let col = if over: theme.text else: theme.dim
  if over: fill(rect(x, y, sz, sz), 8, withAlpha(theme.dim, 0.18))
  strokeCircle(x + sz / 2, y + sz / 2, 10, 1.8, col)
  fillCircle(x + sz / 2, y + sz / 2, 4.5, col)
  hits.add Hit(r: rect(x, y, sz, sz), kind: hkTheme)

const helpSections: array[3, tuple[title: string, rows: seq[(string, string)]]] = [
  ("Entity list", @[("click", "select an entity or a neighbour"), ("wheel", "scroll the list"), ("Up  Down", "previous / next entity (PgUp, PgDn: a page)"),
                    ("/", "search the list"), ("A", "order: strongest / rising in the last 48 h"), ("panel", "change type / not an entity (search: show again)"), ("new n", "only what is new since you last closed the window"), ("Enter", "select the first hit"), ("Esc", "clear the search, then leave it"),
                    ("Backspace", "back to the previous entity"), ("hover", "a headline shows its description"),
                    ("drag", "timeline: ends, band, or a new period"), ("dbl-click", "timeline: all days")]),
  ("General", @[("F1  H", "this window"), ("W", "watch the selected entity (★ top right: news of it)"), ("✦ ⇄", "top right: new links between big entities / duplicates to merge"), ("T", "theme: automatic / light / dark"), ("G", "frosted glass on / off"),
                ("Ctrl+wheel", "strength of the glass"), ("R  F5", "fetch the feeds again"), ("N", "load more entities (wraps round)"), ("- +", "fewer / more nodes (top right, or wheel)"),
                ("V", "switch between the list and the full graph"), ("Esc", "leave a selection")]),
  ("Full graph (V)", @[("wheel", "zoom"), ("drag", "pan, or move a node"), ("click", "select"),
                       ("Ctrl+click", "chain to a second node"), ("Home", "fit the view (or double-click)"), ("Space", "freeze the layout"),
                       ("C", "topic bubbles on / off"), ("K", "collapse topics when zoomed out"), ("D", "show the rest"),
                       ("L", "label density"), ("E", "minimum edge weight"), ("M", "minimum mentions"), ("1-6", "entity types (6: authors)")])]

proc drawHelp() =
  ## The help window: a card over a dimmed window; fades and rises in. A click or Esc closes it.
  if helpE < 0.01: return
  let e = helpE
  fill(rect(0, 0, winW, winH), 0, withAlpha(rgb(0x000000), 0.38'f32 * e))
  let cardWidth = min(winW - 40, 760'f32)
  let colW = (cardWidth - 60) / 2
  var heights: array[3, float32]
  for i, sec in helpSections: heights[i] = 34 + 24 * float32(sec.rows.len)
  let leftH = heights[0] + 14 + heights[1]
  let bodyH = max(leftH, heights[2])
  let ch = 64 + bodyH + 40
  let x = (winW - cardWidth) / 2
  let y = max(10'f32, (winH - ch) / 2) + (1 - e) * 14
  let card = rect(x, y, cardWidth, ch)
  fill(rect(x - 4, y - 4, cardWidth + 8, ch + 10), 20, withAlpha(rgb(0x000000), 0.12'f32 * e))
  fill(card, 16, withAlpha(theme.panel, 0.99'f32 * e))
  stroke(card, 16, 1, withAlpha(theme.panelBorder, e))
  drawText("Keyboard and mouse", fTitle, rect(x + 24, y + 18, cardWidth - 48, 24), withAlpha(theme.text, e))
  drawText("F1, H, Esc or a click closes this window", fSmall, rect(x + 24, y + 42, cardWidth - 48, 16), withAlpha(theme.faint, e))
  proc section(k: int, sx0, sy0: float32) =
    let sec = helpSections[k]
    drawText(sec.title.toUpperAscii, fSmall, rect(sx0, sy0, colW, 16), withAlpha(theme.faint, e))
    var ry = sy0 + 24
    for (key, what) in sec.rows:
      let keyWidth = approxW(key, 11) + 16
      fill(rect(sx0, ry, keyWidth, 20), 6, withAlpha(theme.dim, 0.16'f32 * e))
      drawText(key, fLabel, rect(sx0, ry + 2, keyWidth, 16), withAlpha(theme.text, e))
      drawText(what, fBody, rect(sx0 + 118, ry, colW - 118, 20), withAlpha(theme.dim, e))
      ry += 24
  section(0, x + 24, y + 76)
  section(1, x + 24, y + 76 + heights[0] + 14)
  section(2, x + 36 + colW, y + 76)

proc settingsDone(ok: bool, cfg: AiCfg, feeds: seq[FeedCfg]) =
  if ok:
    ai = cfg
    saveAi(ai)
    sendCmd(Cmd(kind: ckAiReload))
    if feeds != loadFeeds():
      saveFeeds(feeds)
      sendCmd(Cmd(kind: ckFeedsReload))
    status = if ai.enabled and ai.apiKey.len > 0: "AI: " & ai.model & " – rating…" else: "AI off"
  requestRedraw()

proc openSettings() =
  showSettings(ai, loadFeeds(), settingsDone)

proc clusterSlot(cluster: int): int =
  ## Palette index of cluster c: its key (the entity id of its strongest member) mod the palette size, so a topic keeps
  ## its colour from one snapshot to the next as long as its leading entity stays.
  int(((g.clusterKey[cluster] mod ClusterColors) + ClusterColors) mod ClusterColors)

proc cmpP(a, b: P2): int =
  if a.x != b.x: cmp(a.x, b.x) else: cmp(a.y, b.y)

proc convexHull(pts: var seq[P2], hull: var seq[P2]) =
  ## Andrew's monotone chain; `pts` is sorted in place. The hull has no repeated first point.
  hull.setLen(0)
  pts.sort(cmpP)
  if pts.len < 3:
    for point in pts: hull.add point
    return
  template cross(order, a, b: P2): float32 = (a.x - order.x) * (b.y - order.y) - (a.y - order.y) * (b.x - order.x)
  for point in pts:
    while hull.len >= 2 and cross(hull[^2], hull[^1], point) <= 0: hull.setLen(hull.len - 1)
    hull.add point
  let lower = hull.len + 1
  for i in countdown(pts.len - 2, 0):
    let point = pts[i]
    while hull.len >= lower and cross(hull[^2], hull[^1], point) <= 0: hull.setLen(hull.len - 1)
    hull.add point
  hull.setLen(hull.len - 1)

const RingSteps = 12

var
  hullOuter: seq[float32]            # the outer layer of the bubble being drawn
  ringCos, ringSin: array[RingSteps, float32]

for k in 0 ..< RingSteps:
  ringCos[k] = cos(2 * PI * k.float / RingSteps).float32
  ringSin[k] = sin(2 * PI * k.float / RingSteps).float32

proc paddedHull(hull: seq[P2], pad: float32, outp: var seq[float32]) =
  ## The outline `pad` px around the hull: a ring of points around each vertex, hulled again. Rounded corners, and a
  ## group of one or two nodes still gets a capsule.
  hullRing.setLen(0)
  for vertex in hull:
    for k in 0 ..< RingSteps: hullRing.add (vertex.x + ringCos[k] * pad, vertex.y + ringSin[k] * pad)
  convexHull(hullRing, hullTmp)
  outp.setLen(0)
  for point in hullTmp:
    outp.add point.x
    outp.add point.y

proc drawClusters(focusCluster: int) =
  ## The bubbles under the graph: per cluster the convex hull of its drawn nodes, two translucent layers of different
  ## padding give a soft edge. The inner outline is kept for hit tests (clusterAt).
  let clusterCount = g.clusterKey.len
  hullOf.setLen(clusterCount)
  if clusterCount == 0: return
  clusterStart.setLen(0); clusterStart.setLen(clusterCount + 1)
  for i in 0 ..< g.simN:
    if g.cluster[i] >= 0 and shown[i]: inc clusterStart[g.cluster[i] + 1]
  for cluster in 0 ..< clusterCount: clusterStart[cluster + 1] += clusterStart[cluster]
  clusterFill.setLen(0)
  for cluster in 0 ..< clusterCount: clusterFill.add clusterStart[cluster]
  clusterNodes.setLen(clusterStart[clusterCount])
  for i in 0 ..< g.simN:
    let cluster = g.cluster[i]
    if cluster >= 0 and shown[i]:
      clusterNodes[clusterFill[cluster]] = int32(i)
      inc clusterFill[cluster]
  for cluster in 0 ..< clusterCount:
    hullOf[cluster].setLen(0)
    let rangeStart = int(clusterStart[cluster])
    let rangeEnd = int(clusterStart[cluster + 1])
    if rangeEnd - rangeStart < 3: continue
    hullPts.setLen(0)
    var x0, y0 = Inf.float32
    var x1, y1 = -Inf.float32
    for q in rangeStart ..< rangeEnd:
      let i = int(clusterNodes[q])
      let point = (sx(g.x[i]), sy(g.y[i]))
      hullPts.add point
      x0 = min(x0, point[0]); x1 = max(x1, point[0]); y0 = min(y0, point[1]); y1 = max(y1, point[1])
    if x1 < -HullPadOuter or y1 < -HullPadOuter or x0 > winW + HullPadOuter or y0 > winH + HullPadOuter: continue   # off screen
    convexHull(hullPts, hullTmp)
    hullPts.setLen(0)
    for point in hullTmp: hullPts.add point                       # paddedHull reuses hullTmp
    paddedHull(hullPts, HullPadInner, hullOf[cluster])
    paddedHull(hullPts, HullPadOuter, hullOuter)
    let col = theme.cluster[clusterSlot(cluster)]
    let k = (if pathOn: PathDim elif focusCluster >= 0 and cluster != focusCluster: OutsideFocus * 0.6'f32 elif cluster == hoverCluster: 1.5'f32 else: 1'f32)
    fillPolygon(hullOuter, withAlpha(col, 0.02'f32 * k))
    fillPolygon(hullOf[cluster], withAlpha(col, 0.035'f32 * k))

proc clusterAt(x, y: float32): int =
  ## The cluster whose bubble contains the point (the smallest outline wins: a small topic inside a big one); -1 = none.
  result = -1
  if egoMode or not clustersOn or x > plotRight() or y < topH or y > winH - botH + 10: return
  if overviewMode():
    for blob in blobs:
      if (x - blob.x) * (x - blob.x) + (y - blob.y) * (y - blob.y) <= (blob.r + 4) * (blob.r + 4): return blob.c
    return
  var bestLen = high(int)
  for c in 0 ..< hullOf.len:
    let h = hullOf[c]
    let n = h.len div 2
    if n < 3 or n >= bestLen: continue
    var inside = false
    var j = n - 1
    for i in 0 ..< n:
      let xi = h[2 * i]; let yi = h[2 * i + 1]
      let xj = h[2 * j]; let yj = h[2 * j + 1]
      if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi: inside = not inside
      j = i
    if inside:
      result = c
      bestLen = n

proc drawCollapsed() =
  ## Overview: one node per topic (size = entities, position = their centre of mass) with its strongest entity and
  ## count, and the summed relations between the topics as lines. Nodes outside any topic are left out.
  let clusterCount = g.clusterKey.len
  blobs.setLen(0)
  hullOf.setLen(0)
  vis.setLen(0); vis.setLen(g.n)                            # nothing to pick among the single nodes
  visList.setLen(0)
  g.visSat.setLen(0)
  g.visSatOk = true
  var sumX, sumY, sumW = newSeq[float32](clusterCount)
  var cnt = newSeq[int](clusterCount)
  for i in 0 ..< g.n:
    let cluster = int(g.cluster[i])
    if cluster < 0 or cluster >= clusterCount or not shown[i]: continue
    let weight = float32(max(1'i32, g.info[i].mentions))
    sumX[cluster] += g.x[i] * weight; sumY[cluster] += g.y[i] * weight; sumW[cluster] += weight
    inc cnt[cluster]
  for cluster in 0 ..< clusterCount:
    if cnt[cluster] == 0: continue
    blobs.add (cluster, sx(sumX[cluster] / sumW[cluster]), sy(sumY[cluster] / sumW[cluster]), clamp(9'f32 + 5.5'f32 * sqrt(float32(cnt[cluster])), 12'f32, 58'f32), cnt[cluster])
  var slotOf = newSeq[int](clusterCount)
  for cluster in 0 ..< clusterCount: slotOf[cluster] = -1
  for k, blob in blobs: slotOf[blob.c] = k
  if linksDirty:
    links = clusterLinks(g.edges, g.cluster, shown, relOn, edgeTheta)
    linksDirty = false
  if links.len > 0:
    let top = links[0].w
    var drawn = 0
    for link in links:
      if drawn >= 150: break
      let slotA = slotOf[int(link.a)]
      let slotB = slotOf[int(link.b)]
      if slotA < 0 or slotB < 0: continue
      let strength = sqrt(link.w / top)
      line(blobs[slotA].x, blobs[slotA].y, blobs[slotB].x, blobs[slotB].y, 0.6'f32 + 3.4'f32 * strength, withAlpha(theme.dim, 0.12'f32 + 0.35'f32 * strength))
      inc drawn
  for blob in blobs:
    let col = theme.cluster[clusterSlot(blob.c)]
    fillCircle(blob.x, blob.y, blob.r + 7, withAlpha(col, 0.14))
    fillCircle(blob.x, blob.y, blob.r, withAlpha(col, if blob.c == hoverCluster: 0.95'f32 else: 0.78'f32))
    if blob.c == hoverCluster: strokeCircle(blob.x, blob.y, blob.r + 1.5, 2, theme.accent)
  placed.setLen(0)
  var order: seq[int]
  for k in 0 ..< blobs.len: order.add k
  order.sort(proc (a, blob: int): int = cmp(blobs[blob].n, blobs[a].n))
  for k in order:
    let blob = blobs[k]
    let top = g.clusterTop[blob.c][0]
    if top < 0 or int(top) >= g.n: continue
    let text = clip(g.info[top].name, 22) & " · " & $blob.n
    let w = approxW(text, 12) + 10
    let bounds = rect(blob.x - w / 2, blob.y + blob.r + 4, w, 17)
    var free = true
    for p in placed:
      if bounds.left < p.right and bounds.right > p.left and bounds.top < p.bottom and bounds.bottom > p.top:
        free = false
        break
    if not free: continue
    placed.add bounds
    fill(bounds, 4, withAlpha(theme.bg, 0.72'f32))
    drawText(text, fLabelB, bounds, theme.text)

proc curvePoints(x0, y0, x1, y1, bow: float32, n: int, outp: var seq[P2]) =
  ## A quadratic curve from (x0,y0) to (x1,y1) that bows sideways by `bow` of its length.
  let mx = (x0 + x1) / 2 - (y1 - y0) * bow
  let my = (y0 + y1) / 2 + (x1 - x0) * bow
  outp.setLen(0)
  for k in 0 .. n:
    let progress = float32(k) / float32(n)
    let u = 1 - progress
    outp.add (u * u * x0 + 2 * u * progress * mx + progress * progress * x1, u * u * y0 + 2 * u * progress * my + progress * progress * y1)

proc drawEgo(now: int64) =
  ## Default view: a ranked list of the entities on the left; the selected one in the middle with its strongest relations
  ## around it (fixed layout, nothing moves). Clicking a neighbour or a row selects it.
  vis.setLen(0); vis.setLen(g.n)
  visList.setLen(0)
  g.visSat.setLen(0)
  g.visSatOk = true
  hullOf.setLen(0)
  blobs.setLen(0)
  # ---- list
  let listX = 18'f32
  let listY = topH + 40
  let listHeight = max(RowH, winH - botH - listY - 6)
  let rowsFit = max(1, int(listHeight / RowH))
  let q = foldName(searchText)
  if listDirty or q != listQ:                             # O(n) work only when the filters, the graph or the search change
    listDirty = false
    listQ = q
    listShown.setLen(shown.len)
    for i in 0 ..< shown.len: listShown[i] = shown[i] and (not newOnly or isNew(i))
    let built = buildRows(g.info, nameLow, listShown, q, if q.len > 0: loRank else: listOrder)
    listRows = built.rows
    listMax = built.maxMentions
    listHidden = built.hidden
  template rows: untyped = listRows
  let maxMentions = listMax
  listFit = rowsFit
  searchFirst = if rows.len > 0: int(rows[0]) else: -1
  if selected != listSel:
    listSel = selected
    if selected >= 0:
      let k = rows.find(int32(selected))
      if k >= 0 and (k < listTop or k >= listTop + rowsFit): listTop = max(0, k - rowsFit div 2)
  listTop = clamp(listTop, 0, max(0, rows.len - rowsFit))
  let sortBar = rect(listX, topH + 2, ListW, 28)
  fill(sortBar, 14, withAlpha(theme.dim, if searchOn: 0.16'f32 else: 0.09'f32))
  if searchOn: stroke(sortBar, 14, 1.5, withAlpha(theme.accent, 0.55'f32))
  if searchText.len == 0:
    drawT(if searchOn: "Type to search…" else: "Search entities   /", fBody, sortBar.left + 14, sortBar.top + 4, ListW - 60, 20, theme.faint)
  else:
    drawT(searchText, fBody, sortBar.left + 14, sortBar.top + 4, ListW - 60, 20, theme.text)
    if searchOn: fill(rect(sortBar.left + 14 + approxW(searchText, 12.5) + 1, sortBar.top + 7, 1.5, 14), 0, theme.accent)
    drawT("×", fHead, sortBar.right - 28, sortBar.top + 3, 20, 22, theme.dim)
    hits.add Hit(r: rect(sortBar.right - 32, sortBar.top, 32, 28), kind: hkClear)
  drawT($rows.len & (if q.len > 0: " found" elif listOrder == loRise: " rising" else: " entities"), fSmall, listX + 6, topH + 33, 160, 14, theme.faint)
  if q.len == 0:                                          # the order: by strength / rising (A)
    var ox = listX + ListW - 4
    for sortOrder in [loRise, loRank]:
      let label = if sortOrder == loRise: "rising" else: "strongest"
      let w = approxW(label, 10) + 6
      ox -= w
      drawT(label, fSmall, ox, topH + 33, w, 14, if sortOrder == listOrder: theme.text else: theme.faint)
      hits.add Hit(r: rect(ox - 2, topH + 31, w + 4, 18), kind: hkOrder, idx: ord(sortOrder))
      if sortOrder == loRise or newCount > 0:
        ox -= 10
        drawT("·", fSmall, ox, topH + 33, 10, 14, theme.faint)
    if newCount > 0:                                      # only the new ones (since the window was last closed)
      let label = "new " & $newCount
      let w = approxW(label, 10) + 6
      ox -= w
      drawT(label, fSmall, ox, topH + 33, w, 14, if newOnly: theme.fresh else: withAlpha(theme.fresh, 0.7'f32))
      if newOnly: fill(rect(ox, topH + 47, w - 6, 1.5), 0, theme.fresh)
      hits.add Hit(r: rect(ox - 2, topH + 31, w + 4, 18), kind: hkNew)
  hits.add Hit(r: sortBar, kind: hkSearch)
  var hiddenHits: seq[int]                                # entities the user hid that match the search
  if q.len > 0:
    for k, entityName in blockedNames:
      if foldName(entityName).contains(q) and hiddenHits.len < 5: hiddenHits.add k
  if rows.len == 0 and q.len > 0 and hiddenHits.len == 0:
    drawT(if listHidden: "nothing found - matches are hidden by a filter" else: "nothing found", fBody, listX + 14, listY + 6, ListW, 20, theme.faint)
  if hiddenHits.len > 0 and rows.len - listTop < rowsFit:
    var hy = listY + float32(max(0, rows.len - listTop)) * RowH + 6
    for k in hiddenHits:
      if hy + RowH > listY + listHeight: break
      let bounds = rect(listX, hy, ListW, RowH - 2)
      let over = mouseX >= bounds.left and mouseX <= bounds.right and mouseY >= bounds.top and mouseY < bounds.bottom
      if over: fill(bounds, 9, withAlpha(theme.dim, 0.10'f32))
      drawT(clip(blockedNames[k], 22), fBody, listX + 30, hy + (RowH - 20) / 2, ListW - 130, 20, theme.faint)
      drawT("hidden · show again", fSmall, listX + ListW - 118, hy + (RowH - 16) / 2, 116, 16, if over: theme.text else: theme.faint)
      hits.add Hit(r: bounds, kind: hkUnblock, idx: k)
      hy += RowH
  for k in listTop ..< min(rows.len, listTop + rowsFit):
    let i = int(rows[k])
    let y = listY + float32(k - listTop) * RowH
    let bounds = rect(listX, y + 1, ListW, RowH - 2)
    let over = mouseX >= bounds.left and mouseX <= bounds.right and mouseY >= bounds.top and mouseY < bounds.bottom
    let nodeColor = theme.node[g.info[i].kind]
    if i == selected:
      fill(bounds, 9, withAlpha(nodeColor, 0.16'f32))
      fill(rect(listX + 1, y + 7, 3, RowH - 14), 1.5, nodeColor)
    elif over: fill(bounds, 9, withAlpha(theme.dim, 0.10'f32))
    fillCircle(listX + 16, y + RowH / 2, 3.5, nodeColor)
    if isNew(i): strokeCircle(listX + 16, y + RowH / 2, 6.5, 1.5, theme.fresh)
    drawT(clip(g.info[i].name, 28), fBody, listX + 30, y + (RowH - 20) / 2, ListW - 100, 20, if i == selected: theme.text else: theme.dim)
    if listOrder == loRise and q.len == 0:                # rising: the factor instead of the mention bar
      drawT("×" & formatFloat(g.info[i].rise, ffDecimal, 1), fSmall, listX + ListW - 52, y + (RowH - 16) / 2, 48, 16, theme.dim)
    else:
      let bw = 34'f32 * float32(g.info[i].mentions) / float32(maxMentions)
      fill(rect(listX + ListW - 42, y + RowH / 2 - 2, 34, 4), 2, withAlpha(theme.dim, 0.10'f32))
      fill(rect(listX + ListW - 42, y + RowH / 2 - 2, max(3'f32, bw), 4), 2, withAlpha(nodeColor, if i == selected: 0.9'f32 else: 0.55'f32))
    hits.add Hit(r: bounds, kind: hkNode, idx: i)
  if rows.len > rowsFit:
    let thumbHeight = max(24'f32, listHeight * float32(rowsFit) / float32(rows.len))
    let ty = listY + (listHeight - thumbHeight) * float32(listTop) / float32(rows.len - rowsFit)
    fill(rect(listX + ListW + 6, ty, 3, thumbHeight), 1.5, withAlpha(theme.dim, 0.35'f32))
  # ---- the neighbourhood
  let ax0 = listX + ListW + 40
  let ax1 = plotRightNow() - 24
  let ay0 = topH + 8
  let ay1 = winH - botH - 8 - (if selected >= 0 and not pathOn: TlReserve else: 0'f32)   # the timeline strip sits below
  if selected < 0 or selected >= g.n or ax1 - ax0 < 200:
    egoSelId = -1
    egoPrev.setLen(0)
    egoAnimating = false
    if ax1 - ax0 >= 200:
      drawT("Pick an entity to see what it is connected to", fHead, ax0, (ay0 + ay1) / 2 - 20, ax1 - ax0, 24, theme.faint)
      drawT("V shows the full graph", fSmall, ax0, (ay0 + ay1) / 2 + 8, ax1 - ax0, 16, theme.faint)
    return
  var neighbours: seq[tuple[w: float32, j: int, ei: int32]]
  for ei in g.incident(selected):
    let edge = g.edges[ei]
    let j = edge.other(selected)
    let w = g.edgeWeight(edge, now)
    if w >= PruneTheta and shown[j]: neighbours.add (w, j, int32(ei))
  neighbours.sort(proc (spokeAngle, b: (float32, int, int32)): int = cmp(b[0], spokeAngle[0]))
  if neighbours.len > egoMax: neighbours.setLen(egoMax)
  neighbours.sort(proc (spokeAngle, b: (float32, int, int32)): int =                  # neighbours of one relation kind sit together
    let order = cmp(ord(g.edges[spokeAngle[2]].kind), ord(g.edges[b[2]].kind))
    if order != 0: order else: cmp(b[0], spokeAngle[0]))
  let cx = (ax0 + ax1) / 2
  let cy = (ay0 + ay1) / 2
  let rx = max(70'f32, (ax1 - ax0) / 2 - 150)
  let ry = max(60'f32, (ay1 - ay0) / 2 - 30)
  var maxW = 0'f32
  for q in neighbours: maxW = max(maxW, q.w)
  if maxW <= 0: maxW = 1
  var px = newSeq[float32](neighbours.len)
  var py = newSeq[float32](neighbours.len)
  for k in 0 ..< neighbours.len:
    let spokeAngle = -PI / 2 + 2 * PI * float32(k) / float32(neighbours.len)
    px[k] = cx + rx * cos(spokeAngle)
    py[k] = cy + ry * sin(spokeAngle)
  # the labels of each side are spread apart vertically (a label may sit above or below its dot): no overlaps however many
  var dyOf = newSeq[float32](neighbours.len)
  for side in [false, true]:
    var idx: seq[int]
    for k in 0 ..< neighbours.len:
      if (px[k] >= cx) == side: idx.add k
    idx.sort(proc (spokeAngle, b: int): int = cmp(py[spokeAngle], py[b]))
    if idx.len == 0: continue
    let top = ay0 + 14
    let bottom = ay1 - 14
    let gap = min(28'f32, (bottom - top) / float32(max(1, idx.len - 1)))
    var listY = newSeq[float32](idx.len)
    for i in 0 ..< idx.len:
      listY[i] = py[idx[i]]
      if i > 0: listY[i] = max(listY[i], listY[i - 1] + gap)
    if listY[^1] > bottom:
      listY[^1] = bottom
      for i in countdown(idx.len - 2, 0): listY[i] = min(listY[i], listY[i + 1] - gap)
      if listY[0] < top:
        listY[0] = top
        for i in 1 ..< idx.len: listY[i] = max(listY[i], listY[i - 1] + gap)
    elif listY[0] < top:
      listY[0] = top
      for i in 1 ..< idx.len: listY[i] = max(listY[i], listY[i - 1] + gap)
    for i in 0 ..< idx.len: dyOf[idx[i]] = listY[i] - py[idx[i]]
  let sel = g.info[selected]
  let selCol = theme.node[sel.kind]
  # ---- transition to a new entity: the chosen neighbour flies to the middle and grows into the card, the old middle
  # becomes a neighbour or shrinks away, neighbours that stay glide, new ones ride out on their edges, old ones retract
  if egoSelId != sel.id:
    egoFrom = egoPrev
    egoStart = nowMs()
    egoSelId = sel.id
  let prog = clamp(float32(nowMs() - egoStart) / EgoMs, 0'f32, 1'f32)
  let tE = 1 - (1 - prog) * (1 - prog) * (1 - prog)
  let elapsed = float32(nowMs() - egoStart)
  egoAnimating = elapsed < max(EgoMs, EgoPulseAt + EgoPulseMs + EgoPulseGap * float32(neighbours.len))
  template mix(spokeAngle, b, progress: float32): float32 = spokeAngle + (b - spokeAngle) * progress
  proc fromIx(id: int64): int =
    result = -1
    for i, f in egoFrom:
      if f.id == id: return i
  var heroIx = -1                                        # the new middle was a neighbour: it flies in
  for i, f in egoFrom:
    if f.id == sel.id and not f.isCenter: heroIx = i
  var neighbourX = newSeq[float32](neighbours.len)                       # where each neighbour is drawn now
  var neighbourY = newSeq[float32](neighbours.len)
  var neighbourAlpha = newSeq[float32](neighbours.len)                       # its opacity
  var edgeProgress = newSeq[float32](neighbours.len)                       # how much of its edge is drawn (0..1)
  var wasOnScreen = newSeq[bool](neighbours.len)                          # it was on screen before
  var curve: seq[P2]
  var nbIds: seq[int64]
  for k in 0 ..< neighbours.len:
    let id = g.info[neighbours[k].j].id
    nbIds.add id
    let fromIndex = fromIx(id)
    if fromIndex >= 0:
      wasOnScreen[k] = true
      # along an arc around the middle (angle and radius of the ring), not on a straight line: the neighbours that
      # change sides do not cut across each other. From the middle itself (the old card) it is a straight line.
      let u0 = (egoFrom[fromIndex].x - cx) / rx
      let v0 = (egoFrom[fromIndex].y - cy) / ry
      let u1 = (px[k] - cx) / rx
      let v1 = (py[k] - cy) / ry
      let r0 = sqrt(u0 * u0 + v0 * v0)
      let r1 = sqrt(u1 * u1 + v1 * v1)
      if r0 < 0.15 or r1 < 0.15:
        neighbourX[k] = mix(egoFrom[fromIndex].x, px[k], tE)
        neighbourY[k] = mix(egoFrom[fromIndex].y, py[k], tE)
      else:
        let a0 = arctan2(v0, u0)
        var da = arctan2(v1, u1) - a0
        while da > PI: da -= 2 * PI
        while da < -PI: da += 2 * PI
        let ang = a0 + da * tE
        let rad = mix(r0, r1, tE)
        neighbourX[k] = cx + rx * rad * cos(ang)
        neighbourY[k] = cy + ry * rad * sin(ang)
      neighbourAlpha[k] = 1; edgeProgress[k] = 1
    else:                                                # a new neighbour rides out on its edge, one after the other
      let d = min(0.30'f32, float32(k) * 0.022'f32)
      let local = clamp((prog - d) / (1 - d), 0'f32, 1'f32)
      let f = 1 - (1 - local) * (1 - local) * (1 - local)
      curvePoints(cx, cy, px[k], py[k], 0.10, 18, curve)
      let at = f * 18
      let colorIndex = min(17, int(at))
      neighbourX[k] = mix(curve[colorIndex].x, curve[colorIndex + 1].x, at - float32(colorIndex))
      neighbourY[k] = mix(curve[colorIndex].y, curve[colorIndex + 1].y, at - float32(colorIndex))
      neighbourAlpha[k] = f; edgeProgress[k] = f
  let ca = if heroIx >= 0: tE else: 0.35'f32 + 0.65'f32 * tE
  var cname = clip(sel.name, 28)
  var cardWidth = max(200'f32, approxW(cname, 16) + 40)
  let card = rect(cx - cardWidth / 2, cy - 30, cardWidth, 60)
  var cr = card                                          # the card as drawn now (a hero starts as its dot)
  var crad = 16'f32
  var ta = ca
  if heroIx >= 0:
    let h = egoFrom[heroIx]
    cr = Box(left: mix(h.x - h.r, card.left, tE), top: mix(h.y - h.r, card.top, tE),
             right: mix(h.x + h.r, card.right, tE), bottom: mix(h.y + h.r, card.bottom, tE))
    crad = mix(h.r, 16, tE)
    ta = clamp((tE - 0.5'f32) * 2, 0'f32, 1'f32)

  proc pillBox(x, y, dy, bounds: float32, name: string, right: bool): Box =
    ## The label beside the dot at (x, y); dy moves it up or down (the dot stays).
    let textWidth = approxW(name, 13) + 22
    if right: rect(x + bounds + 6, y + dy - 13, textWidth, 26) else: rect(x - bounds - 6 - textWidth, y + dy - 13, textWidth, 26)
  proc pill(x, y, dy, bounds: float32, nodeColor: Color, name: string, right, over: bool, fadeFactor: float32, part = 0) =
    ## part 0: dot and label; 1: the dot only; 2: the label only (so that no dot covers the label of another)
    let box = pillBox(x, y, dy, bounds, name, right)
    if part != 2:
      if abs(dy) > 2:                                    # a short line from the dot to its displaced label
        line(x, y, if right: box.left else: box.right, y + dy, 1.2, withAlpha(nodeColor, 0.45'f32 * fadeFactor))
      fillCircle(x, y, bounds + 5, withAlpha(nodeColor, 0.12'f32 * fadeFactor))
      fillCircle(x, y, bounds, withAlpha(nodeColor, 0.95'f32 * fadeFactor))
    if part == 1: return
    fill(box, 13, withAlpha(theme.panel, (if over: 0.99'f32 else: 0.80'f32) * fadeFactor))
    if over:                                             # under the mouse: tinted, a strong rim, a ring round the dot
      fill(box, 13, withAlpha(nodeColor, 0.20'f32 * fadeFactor))
      stroke(box, 13, 2, withAlpha(nodeColor, fadeFactor))
      strokeCircle(x, y, bounds + 4, 2, withAlpha(nodeColor, fadeFactor))
    else: stroke(box, 13, 1, withAlpha(theme.panelBorder, 0.9'f32 * fadeFactor))
    drawText(name, fLabelB, rect(box.left, y + dy - 9, box.right - box.left, 20), withAlpha(if over: theme.text else: theme.dim, fadeFactor))
  proc edgeUpTo(x0, y0, x1, y1, bow, frac, width: float32, col: Color, alpha: float32) =
    ## The curve from (x0,y0) towards (x1,y1), drawn up to `frac` of its length.
    curvePoints(x0, y0, x1, y1, bow, 18, curve)
    let upTo = frac * 18
    for m in 0 ..< 18:
      if float32(m) >= upTo: break
      let progress = min(1'f32, upTo - float32(m))
      line(curve[m].x, curve[m].y, mix(curve[m].x, curve[m + 1].x, progress), mix(curve[m].y, curve[m + 1].y, progress), width, withAlpha(col, alpha))

  # soft light behind the centre
  fillCircle(cx, cy, 120, withAlpha(selCol, 0.04'f32 * ca))
  fillCircle(cx, cy, 80, withAlpha(selCol, 0.06'f32 * ca))
  # what is going away: the edges retract into the middle ...
  for ego in egoFrom:
    if ego.isCenter or ego.id == sel.id or ego.id in nbIds: continue
    let gx = mix(ego.x, cx, tE)
    let gy = mix(ego.y, cy, tE)
    edgeUpTo(cx, cy, gx, gy, 0.10, 1, (1.4'f32 + 3.6'f32 * ego.s) * (1 - tE), theme.rel[ego.rk], (0.28'f32 + 0.5'f32 * ego.s) * (1 - tE))
  # relations: gently curved, thickness = strength
  for k, q in neighbours:
    let edge = g.edges[q.ei]
    let strength = sqrt(q.w / maxW)
    let col = theme.rel[edge.kind]
    let alpha = (0.28'f32 + 0.5'f32 * strength) * (if wasOnScreen[k]: 1'f32 else: 0.4'f32 + 0.6'f32 * edgeProgress[k])
    let width = (1.4'f32 + 3.6'f32 * strength) * (if wasOnScreen[k]: 1'f32 else: 0.3'f32 + 0.7'f32 * edgeProgress[k])
    if wasOnScreen[k]:
      edgeUpTo(cx, cy, neighbourX[k], neighbourY[k], 0.10, 1, width, col, alpha)
    else:
      edgeUpTo(cx, cy, px[k], py[k], 0.10, edgeProgress[k], width, col, alpha)
    if edge.dir != 0 and edgeProgress[k] > 0.999:
      curvePoints(cx, cy, neighbourX[k], neighbourY[k], 0.10, 18, curve)
      let n = curve.high
      if (edge.dir == 1) == (int(edge.a) == selected): drawArrow(curve[n - 1].x, curve[n - 1].y, curve[n].x, curve[n].y, 12, alpha + 0.15, col)
      else: drawArrow(curve[1].x, curve[1].y, curve[0].x, curve[0].y, 30, alpha + 0.15, col)
  # a light pulse runs once along every edge, in the direction of the relation (undirected: out of the middle)
  for k, q in neighbours:
    if edgeProgress[k] < 0.999: continue
    let t0 = (elapsed - EgoPulseAt - EgoPulseGap * float32(k)) / EgoPulseMs
    if t0 <= 0 or t0 >= 1: continue
    let edge = g.edges[q.ei]
    let inward = edge.dir != 0 and (edge.dir == 1) != (int(edge.a) == selected)           # neighbour -> middle
    curvePoints(cx, cy, neighbourX[k], neighbourY[k], 0.10, 18, curve)
    let fade = sin(t0 * PI)
    for tail in 0 .. 4:
      var progress = t0 - float32(tail) * 0.035'f32
      if progress < 0: continue
      let tt = 1 - (1 - progress) * (1 - progress)                                              # eases out
      let at = (if inward: 1 - tt else: tt) * 18
      let colorIndex = clamp(int(at), 0, 17)
      let x = mix(curve[colorIndex].x, curve[colorIndex + 1].x, at - float32(colorIndex))
      let y = mix(curve[colorIndex].y, curve[colorIndex + 1].y, at - float32(colorIndex))
      fillCircle(x, y, 3.6'f32 - float32(tail) * 0.6'f32, withAlpha(if isDark: rgb(0xFFFFFF) else: theme.path, 0.85'f32 * fade * (1 - float32(tail) * 0.2'f32)))
  # ... and their dots shrink after them; the label of the entity that flies in fades out where it was
  for ego in egoFrom:
    if ego.isCenter: continue
    if ego.id == sel.id:
      let la = 1 - clamp(prog * 3, 0'f32, 1'f32)
      if la > 0.01: pill(ego.x, ego.y, ego.dy, ego.r, theme.node[ego.kind], ego.name, ego.right, false, la)
    elif ego.id notin nbIds:
      pill(mix(ego.x, cx, tE), mix(ego.y, cy, tE), ego.dy * (1 - tE), ego.r * (1 - 0.6'f32 * tE), theme.node[ego.kind], ego.name, ego.right, false, 1 - tE)
  # neighbours: a dot on the ring and a rounded label beside it
  # two passes: all dots first, then all labels, so a dot never covers the label of its neighbour
  for pass in 1 .. 2:
    for k, q in neighbours:
      let j = q.j
      let n = g.info[j]
      let nodeColor = theme.node[n.kind]
      let bounds = 6'f32 + min(8'f32, sqrt(float32(n.mentions)))
      let x = neighbourX[k]
      let y = neighbourY[k]
      let name = clip(n.name, 26)
      let rightSide = px[k] >= cx
      let box = pillBox(x, y, dyOf[k], bounds, name, rightSide)
      let overBox = mouseX >= box.left and mouseX <= box.right and mouseY >= box.top and mouseY <= box.bottom
      let over = overBox or (mouseX >= x - bounds - 2 and mouseX <= x + bounds + 2 and mouseY >= y - bounds - 2 and mouseY <= y + bounds + 2)
      pill(x, y, dyOf[k], bounds, nodeColor, name, rightSide, over, neighbourAlpha[k], pass)
      if pass == 1 and edgeIsNew(g.edges[q.ei]): strokeCircle(x, y, bounds + 7, 1.5, withAlpha(theme.fresh, 0.9'f32 * neighbourAlpha[k]))   # a new relation
      if pass == 2:
        hits.add Hit(r: rect(box.left, box.top, box.right - box.left, box.bottom - box.top), kind: hkNode, idx: j)
        hits.add Hit(r: rect(x - bounds - 2, y - bounds - 2, 2 * bounds + 4, 2 * bounds + 4), kind: hkNode, idx: j)
  # the old middle, if it is not a neighbour now: its card shrinks away
  for ego in egoFrom:
    if not ego.isCenter or ego.id == sel.id or ego.id in nbIds: continue
    let ow = max(200'f32, approxW(ego.name, 16) + 40)
    let scale = 1 - 0.5'f32 * tE
    let oc = rect(cx - ow * scale / 2, cy - 30 * scale, ow * scale, 60 * scale)
    fill(oc, 16, withAlpha(theme.panel, 0.99'f32 * (1 - tE)))
    stroke(oc, 16, 2, withAlpha(theme.node[ego.kind], 0.95'f32 * (1 - tE)))
    drawText(ego.name, fLabelB, rect(oc.left, cy - 20 * scale, ow * scale, 22), withAlpha(theme.text, 1 - tE))
  # the selected entity: a card in the middle
  fill(rect(cr.left - 6, cr.top - 6, cr.right - cr.left + 12, cr.bottom - cr.top + 12), crad + 6, withAlpha(selCol, 0.14'f32 * ca))
  fill(cr, crad, withAlpha(theme.panel, 0.99'f32 * (if heroIx >= 0: 1'f32 else: ca)))
  stroke(cr, crad, 2, withAlpha(selCol, 0.95'f32 * (if heroIx >= 0: 1'f32 else: ca)))
  drawText(cname, fLabelB, rect(card.left, cy - 20, cardWidth, 22), withAlpha(theme.text, ta))
  drawText(typeNames[sel.kind] & " · " & $sel.mentions & " mentions · " & $neighbours.len & " shown", fLabel, rect(card.left, cy + 4, cardWidth, 16), withAlpha(theme.dim, ta))
  egoPrev.setLen(0)
  egoPrev.add (sel.id, cx, cy, 30'f32, sel.kind, cname, false, rkCo, 1'f32, true, 0'f32)
  for k in 0 ..< neighbours.len:
    let n = g.info[neighbours[k].j]
    egoPrev.add (n.id, neighbourX[k], neighbourY[k], 6'f32 + min(8'f32, sqrt(float32(n.mentions))), n.kind, clip(n.name, 26), px[k] >= cx,
                 g.edges[neighbours[k].ei].kind, sqrt(neighbours[k].w / maxW), false, dyOf[k])
  if neighbours.len == 0:
    drawT("no relations above the threshold", fSmall, cx - 100, cy + 50, 200, 16, theme.faint)

proc drawGraph(now: int64) =
  if egoMode:
    drawEgo(now)
    return
  if overviewMode():
    drawCollapsed()
    return
  # a found path replaces the other two kinds of focus
  let pathMode = pathOn and onPath.len == g.n and pathEdgeMask.len == g.edges.len
  let focus = if fade > 0.01 and fadeFocus < g.n and not pathMode: fadeFocus else: -1
  # cluster focus: a picked bubble, else the cluster of the selected node; everything outside it is dimmed a little
  let focusCluster = if not clustersOn or pathMode: -1
           elif clusterSel >= 0 and clusterSel < g.clusterKey.len: clusterSel
           elif selected >= 0 and selected < g.n: int(g.cluster[selected])
           else: -1
  template outside(i: int): bool = focusCluster >= 0 and int(g.cluster[i]) != focusCluster
  if clustersOn: drawClusters(focusCluster) else: hullOf.setLen(0)
  nearMask.setLen(0)
  nearMask.setLen(g.n)
  template near: untyped = nearMask
  if focus >= 0:
    near[focus] = true
    for ei in g.incident(focus):
      near[g.edges[ei].other(focus)] = true
  if pathMode:
    for i32 in pathNodes: near[i32] = true
  let right = plotRight()
  template inView(x, y: float32): bool = x > -60 and x < right + 60 and y > topH - 60 and y < winH + 60

  # labels, decided first because only labelled nodes are shown: focus first, then the strongest nodes; a label is
  # skipped when it would overlap one already placed
  placed.setLen(0)
  toDraw.setLen(0)
  vis.setLen(0)
  vis.setLen(g.n)
  var budget = int(density * float32(36 + int(zoom * 40)))
  let reveal = if showDetail: 1'f32 else: 0'f32
  # a satellite that is selected or in the neighbourhood of the focus is shown at any zoom (selecting one zooms out to its relations)
  template satFade(i: int): float32 = (if i >= g.simN and not near[i] and i != selected: reveal else: 1'f32)
  # a selected node: everything outside its neighbourhood is left out once the fade is nearly through (before: dimmed)
  let hideRest = focus >= 0 and selected >= 0 and fadeFocus == selected and fade > 0.85'f32
  gridCols = int((right + GridX0 + 200) / GridW) + 1
  gridRows = int((winH + GridY0 + 100) / GridH) + 1
  gridHead.setLen(0); gridHead.setLen(gridCols * gridRows)
  for color in gridHead.mitems: color = -1
  gridNext.setLen(0); gridRect.setLen(0)
  visList.setLen(0)
  g.visSat.setLen(0)
  template cellX(v: float32): int = clamp(int((v + GridX0) / GridW), 0, gridCols - 1)
  template cellY(v: float32): int = clamp(int((v + GridY0) / GridH), 0, gridRows - 1)
  proc place(i: int, big, draw: bool, force = false) =
    let size = if big: 12.5'f32 else: 11'f32
    let w = labelLen[i] * size * 0.56'f32 + 8
    let x = sx(g.x[i])
    let y = sy(g.y[i]) + g.radius[i] * zoom + 2
    let bounds = rect(x - w / 2, y, w, 15)
    let cx0 = cellX(bounds.left)
    let cx1 = cellX(bounds.right)
    let cy0 = cellY(bounds.top)
    let cy1 = cellY(bounds.bottom)
    for cy in cy0 .. cy1:
      for cx in cx0 .. cx1:
        var edge = gridHead[cy * gridCols + cx]
        while edge >= 0:
          let p = placed[gridRect[edge]]
          if not force and bounds.left < p.right and bounds.right > p.left and bounds.top < p.bottom and bounds.bottom > p.top: return
          edge = gridNext[edge]
    for cy in cy0 .. cy1:
      for cx in cx0 .. cx1:
        gridRect.add int32(placed.len)
        gridNext.add gridHead[cy * gridCols + cx]
        gridHead[cy * gridCols + cx] = int32(gridRect.high)
    placed.add bounds
    vis[i] = true
    visList.add int32(i)
    if i >= g.simN: g.visSat.add int32(i)
    if draw: toDraw.add (i, big, bounds)
  if pathMode:                                            # the chain is always labelled, whatever it overlaps
    for i32 in pathNodes: place(int(i32), true, true, true)
  if focus >= 0:
    place(focus, true, true)
    for ei in g.incident(focus):
      let j = g.edges[ei].other(focus)
      if shown[j]: place(j, false, true)
  for i in 0 ..< g.simN:
    if budget <= 0: break
    if not shown[i] or vis[i] or (hideRest and not near[i]): continue
    let x = sx(g.x[i])
    let y = sy(g.y[i])
    if not inView(x, y): continue
    place(i, false, true)                              # with a focus the other labels fade out, see below
    dec budget
  # the satellites have a budget of their own (the core would use up a shared one) that grows with the reveal, so that
  # between RevealZoom and RevealZoom + 0.3 they appear one after the other, each fading in
  var satBudget = int(reveal * density * float32(24 + int(zoom * 40)))
  if reveal > 0:
    for i in g.simN ..< g.n:
      if satBudget <= 0: break
      if not shown[i] or vis[i] or (hideRest and not near[i]): continue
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
  proc drawEdge(edge: EdgeInfo, bright: bool) =
    let fadeValue = int(edge.a)
    let toNode = int(edge.b)
    if not (vis[fadeValue] and vis[toNode]): return
    let w = g.edgeWeight(edge, now)
    if w < edgeTheta or not relOn[edge.kind]: return
    let x0 = sx(g.x[fadeValue])
    let y0 = sy(g.y[fadeValue])
    let x1 = sx(g.x[toNode])
    let y1 = sy(g.y[toNode])
    if not (inView(x0, y0) or inView(x1, y1)): return
    inc drawnEdges
    let strength = min(1'f32, w / 6)
    let fadeSat = min(satFade(fadeValue), satFade(toNode))
    var alpha = 0.06'f32 + 0.30'f32 * strength
    var width = 0.5'f32 + 1.0'f32 * strength
    if bright:
      alpha += (0.9'f32 - alpha) * fade
      width += 0.8 * fade
    elif focus >= 0: alpha *= 1 - 0.88'f32 * fade
    elif edge.kind != rkCo: alpha = max(alpha, 0.25'f32)
    alpha *= fadeSat
    if focusCluster >= 0 and outside(fadeValue) and outside(toNode): alpha *= OutsideFocus
    if pathMode: alpha *= PathDim
    if bright:                                            # on top of the batches: straight away
      line(x0, y0, x1, y1, width, withAlpha(theme.rel[edge.kind], alpha))
      if edge.dir != 0 and alpha > 0.2:
        if edge.dir == 1: drawArrow(x0, y0, x1, y1, g.radius[toNode] * zoom + 2, alpha, theme.rel[edge.kind])
        else: drawArrow(x1, y1, x0, y0, g.radius[fadeValue] * zoom + 2, alpha, theme.rel[edge.kind])
    else:
      let alphaStep = int(alpha * AlphaSteps + 0.5'f32)
      if alphaStep <= 0: return
      # a plain co-occurrence inside one cluster takes a tint of the cluster colour (slot 4 + palette index); the
      # relation kinds with a meaning keep their colour and the bridges between clusters stay grey
      var colorSlot = ord(edge.kind)
      if clustersOn and edge.kind == rkCo and g.cluster[fadeValue] >= 0 and g.cluster[fadeValue] == g.cluster[toNode]:
        colorSlot = ColorSlots + clusterSlot(g.cluster[fadeValue])
      let key = (colorSlot * (AlphaSteps + 1) + min(alphaStep, AlphaSteps)) * WidthSteps + min(int(width * 4 + 0.5'f32), WidthSteps - 1)
      if edgeBuf.len == 0: edgeBuf.setLen((ColorSlots + ClusterColors) * (AlphaSteps + 1) * WidthSteps)
      if edgeBuf[key].len == 0: edgeUsed.add key
      edgeBuf[key].add [x0, y0, x1, y1]                   # arrows only on the focused node's edges and on the chain
  proc flushEdges() =
    for key in edgeUsed:
      let widthStep = key mod WidthSteps
      let rest = key div WidthSteps
      let alphaStep = rest mod (AlphaSteps + 1)
      let slot = rest div (AlphaSteps + 1)
      let base = if slot < ColorSlots: theme.rel[RelKind(slot)]
                 else:                                    # grey co-occurrence tinted halfway towards the cluster colour
                   let progress = theme.cluster[slot - ColorSlots]
                   let bounds = theme.rel[rkCo]
                   Color(r: (bounds.r + progress.r) / 2, g: (bounds.g + progress.g) / 2, b: (bounds.b + progress.b) / 2, a: 1)
      lines(edgeBuf[key], float32(widthStep) / 4, withAlpha(base, float32(alphaStep) / AlphaSteps))
      edgeBuf[key].setLen(0)
    edgeUsed.setLen(0)
    for fadeValue in arrows: drawArrow(fadeValue.x0, fadeValue.y0, fadeValue.x1, fadeValue.y1, fadeValue.gap, fadeValue.alpha, theme.rel[fadeValue.kind])
    arrows.setLen(0)
  edgeCand.setLen(0)                                      # only edges between labelled nodes are drawn: look at those
  for i32 in visList:                                     # the other end comes from adjOther: no read of the (huge) edge array
    let i = int(i32)
    for q in g.adjStart[i] ..< g.adjStart[i + 1]:
      let j = int(g.adjOther[q])
      if j > i and vis[j]:
        let ei = g.adjEdge[q]
        edgeCand.add (g.edges[ei].w, ei)
  edgeCand.sort(proc(fadeValue, toNode: (float32, int32)): int =
    let color = cmp(toNode[0], fadeValue[0])
    if color != 0: color else: cmp(fadeValue[1], toNode[1]))
  lap(4)
  for (_, ei) in edgeCand:
    if drawnEdges >= MaxEdgesDrawn: break
    let edge = g.edges[ei]
    if focus >= 0 and (int(edge.a) == focus or int(edge.b) == focus): continue
    if pathMode and pathEdgeMask[ei]: continue
    drawEdge(edge, false)
  flushEdges()
  if focus >= 0:
    for ei in g.incident(focus): drawEdge(g.edges[ei], true)
  if pathMode:
    # the chain: a wide soft glow, a bright core, an arrowhead in the direction source -> target, and for a few seconds
    # a light pulse travelling along every link
    let age = nowMs() - pathStart
    let pulse = if age < PulseMs: 1'f32 - float32(age) / float32(PulseMs) else: 0'f32
    let pathColor = theme.path
    for k in 0 ..< pathEdgeIdx.len:
      let fadeValue = int(pathNodes[k])
      let toNode = int(pathNodes[k + 1])
      let x0 = sx(g.x[fadeValue])
      let y0 = sy(g.y[fadeValue])
      let x1 = sx(g.x[toNode])
      let y1 = sy(g.y[toNode])
      line(x0, y0, x1, y1, 9, withAlpha(pathColor, 0.20))
      line(x0, y0, x1, y1, 3.2, withAlpha(pathColor, 0.95))
      drawArrow(x0, y0, x1, y1, g.radius[toNode] * zoom + 3, 0.95, pathColor)
      if pulse > 0:
        let progress = (float32(age) * 0.0006'f32 + float32(k) * 0.25'f32) mod 1'f32
        fillCircle(x0 + (x1 - x0) * progress, y0 + (y1 - y0) * progress, 3.6, withAlpha(rgb(0xFFFFFF), 0.9'f32 * pulse))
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
    let bounds = g.radius[i] * zoom
    let offPath = pathMode and not onPath[i]
    let dim = (focus >= 0 and not near[i]) or offPath
    let color = theme.node[g.info[i].kind]
    if g.info[i].heat >= hot and not dim:                         # mentioned a lot within the last 48 h: a halo
      strokeCircle(x, y, bounds + 3 + min(5'f32, g.info[i].heat * 0.4'f32), 1.5, withAlpha(color, 0.30'f32))
    if not dim and isNew(i): strokeCircle(x, y, bounds + 2, 1.5, theme.fresh)
    let nodeDim = if offPath: PathDim elif outside(i): OutsideFocus else: 1'f32
    fillCircle(x, y, bounds, withAlpha(color, (if dim and not offPath: 0.92'f32 - 0.74'f32 * fade else: 0.92'f32) * satFade(i) * nodeDim))
    if pathMode and onPath[i]:                                    # the chain's nodes glow
      strokeCircle(x, y, bounds + 5, 5, withAlpha(theme.path, 0.22))
      strokeCircle(x, y, bounds + 2.5'f32, 2.5, theme.path)
    if clustersOn and g.cluster[i] >= 0 and not dim:             # rim in the colour of the cluster
      strokeCircle(x, y, bounds + 0.9'f32, 1.3, withAlpha(theme.cluster[clusterSlot(g.cluster[i])], 0.75'f32 * satFade(i) * nodeDim))
    if i == selected or i == hover:
      strokeCircle(x, y, bounds + 1.5, 2, theme.accent)

  lap(2)
  for progress in toDraw:
    let fadeValue = (if focus < 0: 1'f32 elif near[progress.i]: fade else: 1 - fade) * satFade(progress.i) *   # the neighbourhood fades in, the rest out
            (if pathMode and not onPath[progress.i]: PathDim elif outside(progress.i): 0.7'f32 else: 1'f32)
    if fadeValue < 0.03: continue
    fill(progress.r, 4, withAlpha(theme.bg, 0.72'f32 * fadeValue))
    drawText(labelName[progress.i], if progress.big: fLabelB else: fLabel, progress.r, withAlpha(theme.text, fadeValue))

proc drawTooltip() =
  let n = g.info[hover]
  var rel = 0
  var tie = -1                                                        # the edge that ties it to the middle
  for ei in g.incident(hover):
    inc rel
    if tie < 0 and selected >= 0 and selected < g.n and hover != selected and g.edges[ei].other(hover) == selected: tie = int(ei)
  var lines: seq[(string, Color)]
  lines.add (typeNames[n.kind] & " · " & $n.mentions & " mentions · " & $rel & " relations", theme.dim)
  if tie >= 0:
    block:
      let edge = g.edges[tie]
      var relName = relNames[edge.kind].toLowerAscii.replace('_', '-')
      if edge.dir != 0:
        let fromMid = (edge.dir == 1) == (int(edge.a) == selected)
        relName.add (if fromMid:" · " & clip(g.info[selected].name, 14) & " -> this" else: " · this -> " & clip(g.info[selected].name, 14))
      lines.add (relName & " · weight " & formatFloat(edge.w, ffDecimal, 2), theme.text)
  var trend = ""
  if n.rise > 1.5: trend = "rising ×" & formatFloat(n.rise, ffDecimal, 1) & " · "
  elif n.heat >= hot: trend = "much mentioned · "
  if n.rated: trend.add "AI " & $int(n.importance) & "/10 · "
  lines.add (trend & "first seen " & ago(n.firstSeen), theme.faint)
  lines.add ("last seen " & ago(n.lastSeen), theme.faint)
  let cluster = if clustersOn and hover < g.cluster.len: int(g.cluster[hover]) else: -1
  let hasTopic = cluster >= 0 and cluster < g.clusterTop.len and g.clusterTop[cluster][0] >= 0 and int(g.clusterTop[cluster][0]) < g.n
  let w = 250'f32
  let h = 32'f32 + 16'f32 * float32(lines.len) + (if hasTopic: 16'f32 else: 0'f32)
  var x = mouseX + 16
  var y = mouseY + 16
  if x + w > winW - 8: x = mouseX - w - 12
  if y + h > winH - 8: y = mouseY - h - 12
  x = max(8'f32, min(x, winW - w - 8))                                # small window: stay inside it
  y = max(8'f32, min(y, winH - h - 8))
  fill(rect(x, y, w, h), 6, theme.tipBg)
  stroke(rect(x, y, w, h), 6, 1, theme.tipBorder)
  drawT(clip(n.name, 32), fHead, x + 10, y + 6, w - 20, 18, theme.text)
  var listY = y + 26
  for (relName, col) in lines:
    drawT(clip(relName, 44), fSmall, x + 10, listY, w - 20, 16, col)
    listY += 16
  if hasTopic:
    fillCircle(x + 14, listY + 8, 4, theme.cluster[clusterSlot(cluster)])
    drawT("topic " & clip(g.info[g.clusterTop[cluster][0]].name, 28), fSmall, x + 24, listY, w - 34, 16, theme.faint)

proc drawClusterTip(cluster: int) =
  ## Header of a topic: its three strongest entities.
  var names: seq[string]
  for t in g.clusterTop[cluster]:
    if t >= 0 and int(t) < g.n: names.add clip(g.info[t].name, 30)
  var members = 0
  for i in 0 ..< g.n:
    if g.cluster[i] == int32(cluster): inc members
  let w = 230'f32
  let h = 28'f32 + 17'f32 * float32(names.len)
  var x = mouseX + 16
  var y = mouseY + 16
  if x + w > winW - 8: x = mouseX - w - 12
  if y + h > winH - 8: y = mouseY - h - 12
  let col = theme.cluster[clusterSlot(cluster)]
  fill(rect(x, y, w, h), 6, theme.tipBg)
  stroke(rect(x, y, w, h), 6, 1, theme.tipBorder)
  fillCircle(x + 14, y + 14, 4.5, col)
  drawT("Topic · " & $members & " entities", fHead, x + 26, y + 5, w - 36, 18, theme.text)
  for k, name in names: drawT(name, fSmall, x + 14, y + 26 + 17 * float32(k), w - 28, 16, theme.dim)

proc drawChain() =
  ## The story chain beside the graph: one card per hop with the article that joins the two entities (laid out by
  ## overlay.nim when the worker's answer arrived; here it is only read).
  let x0 = winW - panelW * panelE
  fill(rect(x0, topH - 8, panelW, winH - topH + 8), 0, withAlpha(theme.panel, panelAlpha()))
  fill(rect(x0, topH - 8, 1, winH - topH + 8), 0, theme.panelBorder)
  let x = x0 + 18
  let w = panelW - 36
  var y = topH + 4
  drawT(chainTitle, fHead, x, y, w, 20, theme.text)
  y += 22
  drawT(chainSub, fSmall, x, y, w, 16, theme.faint)
  y += 28
  if not chainLoaded:
    drawT("loading…", fSmall, x, y, w, 16, theme.faint)
    return
  for card in chain:
    if y + card.y + card.h > winH - 70: break                         # the gear sits bottom right
    let cy = y + card.y
    let bounds = rect(x - 8, cy, w + 16, card.h)
    fill(bounds, 6, withAlpha(theme.dim, 0.10))
    fill(rect(x - 8, cy + 6, 3, card.h - 12), 1.5, theme.path)
    drawT(card.head, fHead, x + 4, cy + CardPad, w - 8, HeadH, theme.text)
    var ty = cy + CardPad + HeadH
    for line in card.title:
      drawT(line, fSmall, x + 4, ty, w - 8, LineH, if card.hasArticle: theme.text else: theme.faint)
      ty += LineH
    if card.hasArticle:
      drawT(card.meta, fSmall, x + 4, ty, w - 8, LineH, theme.faint)
      hits.add Hit(r: bounds, kind: hkUrl, url: chainHops[card.hop].url)
  drawT("Esc: leave the path", fSmall, x, winH - 66, w, 16, theme.faint)

proc drawPanel() =
  let n = g.info[selected]
  let x0 = winW - panelW * panelE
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
      let crumbs = crumbList
      var parts: seq[(string, int)]                              # name, crumb index (-1 = the current one)
      for k, (id, _) in crumbs:
        let j = int(idIndex.getOrDefault(id, -1))
        let name = if j >= 0: clip(g.info[j].name, 14) else: "?"
        parts.add (name, k)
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
        let (name, k) = parts[q]
        let textWidth = approxW(name, 11)
        drawT(name, fSmall, cx, y, textWidth + 8, 16, if k < 0: theme.text else: theme.dim)
        if k >= 0: hits.add Hit(r: rect(cx, y, textWidth, 16), kind: hkCrumb, idx: k)
        cx += textWidth
        if q < parts.high:
          drawT("›", fSmall, cx + 4, y, 12, 16, theme.faint)
          cx += 16
      y += 24
  fillCircle(x + 5, y + 11, 5, theme.node[n.kind])
  drawT(clip(n.name, 28), fTitle, x + 18, y, w - 44, 24, theme.text)
  block:                                                          # the star: watch this entity (W)
    let on = n.id in watched
    let sr = rect(x + w - 24, y, 24, 24)
    let over = mouseX >= sr.left and mouseX <= sr.right and mouseY >= sr.top and mouseY <= sr.bottom
    drawText(if on: "★" else: "☆", fTitle, sr, if on: theme.fresh elif over: theme.text else: theme.faint)
    hits.add Hit(r: sr, kind: hkStar, idx: selected)
  y += 28
  drawT(typeNames[n.kind] & " · " & $n.mentions & " mentions" & (if n.rated: " · AI " & $int(n.importance) & "/10" else: ""),
        fBody, x, y, w, 18, theme.dim)
  y += 18
  drawT("first seen " & ago(n.firstSeen) & " · last seen " & ago(n.lastSeen), fSmall, x, y, w, 16, theme.faint)
  y += 20
  if n.kind != etAuthor:                                  # the user's corrections: type, "not an entity"
    var listX = x
    for (label, kind) in [("change type", hkTypeEdit), ("not an entity", hkBlock)]:
      let labelWidth = approxW(label, 11) + 4
      let bounds = rect(listX, y, labelWidth, 16)
      let over = mouseX >= bounds.left and mouseX <= bounds.right and mouseY >= bounds.top and mouseY <= bounds.bottom
      drawT(label, fSmall, listX, y, labelWidth + 4, 16, if over or (kind == hkTypeEdit and typeEditOn): theme.text else: theme.faint)
      fill(rect(listX, y + 15, labelWidth - 4, 1), 0, withAlpha(theme.faint, 0.5'f32))
      hits.add Hit(r: bounds, kind: kind, idx: selected)
      listX += labelWidth + 14
    y += 20
    if typeEditOn:
      var cx = x
      for entityType in etOrg .. etLaw:
        cx += chip(cx, y, typeNames[entityType], theme.node[entityType], entityType == n.kind, hkSetType, ord(entityType)) + 4
      y += 28
  if detail.kind == umDetail and detail.aliases.len > 0:
    drawT("also: " & clip(detail.aliases.join(", "), 44), fSmall, x, y, w, 16, theme.faint)
    y += 20
  for k, merge in merges:                                     # a probable duplicate of this entity: merge it here
    if merge.keep != n.id and merge.drop != n.id: continue
    let other = if merge.keep == n.id: merge.dropName else: merge.keepName
    let q = "Same as " & clip(other, 22) & "?"
    drawT(q, fSmall, x, y + 3, w - 110, 16, theme.fresh)
    for (label, kind, bx) in [("merge", hkMergeYes, x + w - 100), ("no", hkMergeNo, x + w - 36)]:
      let buttonRect = rect(bx, y, (if kind == hkMergeYes: 56'f32 else: 36'f32), 22)
      let over = mouseX >= buttonRect.left and mouseX <= buttonRect.right and mouseY >= buttonRect.top and mouseY <= buttonRect.bottom
      fill(buttonRect, 11, withAlpha(if kind == hkMergeYes: theme.fresh else: theme.dim, if over: 0.35'f32 else: 0.16'f32))
      drawText(label, fLabel, rect(buttonRect.left, buttonRect.top + 4, buttonRect.right - buttonRect.left, 16), theme.text)
      hits.add Hit(r: buttonRect, kind: kind, idx: k)
    y += 28
    break
  y += 6
  drawT("RELATIONS", fSmall, x, y, w, 16, theme.faint)
  y += 20
  var rows: seq[(float32, int, int)]                              # weight, neighbour, edge
  let now = getTime().toUnix
  for ei in g.incident(selected):
    let edge = g.edges[ei]
    let wv = g.edgeWeight(edge, now)
    if wv >= PruneTheta: rows.add (wv, edge.other(selected), ei)
  rows.sort(proc(a, b: (float32, int, int)): int = cmp(b[0], a[0]))
  if rows.len == 0: drawT("none above the threshold", fSmall, x, y, w, 16, theme.faint)
  for k in 0 ..< min(rows.len, 9):
    let (wv, j, ei) = rows[k]
    let edge = g.edges[ei]
    fill(rect(x, y + 5, 3, 11), 0, theme.rel[edge.kind])
    var arrow = ""
    if edge.dir != 0: arrow = (if (edge.dir == 1) == (int(edge.a) == selected): "→ " else: "← ")
    drawT(arrow & clip(g.info[j].name, 26), fBody, x + 10, y, w - 70, 18, if shown[j]: theme.text else: theme.faint)
    drawT(formatFloat(wv, ffDecimal, 1), fRight, x + w - 56, y, 56, 18, theme.faint)
    hits.add Hit(r: rect(x, y, w, 20), kind: hkNode, idx: j)
    y += 21
  if rows.len > 9:
    drawT("+ " & $(rows.len - 9) & " more", fSmall, x, y, w, 16, theme.faint)
    y += 18
  y += 10
  if detail.kind == umDetail and detail.srcTotal > 0:
    # the media spectrum: who reports on it, one stacked bar and the biggest outlets below it
    drawT("SOURCES · " & $detail.srcTotal & " articles", fSmall, x, y, w, 16, theme.faint)
    y += 20
    var bx = x
    for k, n in detail.srcCounts:
      let sourceWidth = w * float32(n) / float32(detail.srcTotal)
      fill(rect(bx, y, max(1'f32, sourceWidth - 1.5'f32), 6), 2, theme.cluster[k mod theme.cluster.len])
      bx += sourceWidth
    if bx < x + w - 1: fill(rect(bx, y, x + w - bx, 6), 2, withAlpha(theme.dim, 0.18'f32))
    y += 12
    var listX = x
    var lines = 1
    for k, d in detail.srcDomains:
      let label = clip(d, 22) & " " & $detail.srcCounts[k]
      let labelWidth = approxW(label, 11) + 18
      if listX + labelWidth > x + w and listX > x:
        if lines == 2: break
        inc lines
        listX = x
        y += 17
      fillCircle(listX + 4, y + 8, 3.5, theme.cluster[k mod theme.cluster.len])
      drawT(label, fSmall, listX + 11, y, labelWidth, 16, theme.dim)
      listX += labelWidth
    y += 26
  let nowT = getTime().toUnix
  let inside = if detail.kind == umDetail: headlinesInRange(nowT) else: 0
  drawT("HEADLINES" & (if detail.kind == umDetail and inside != detail.headlines.len: " · " & $inside & " of " & $detail.headlines.len else: ""),
        fSmall, x, y, w, 16, theme.faint)
  y += 20
  if detail.kind != umDetail: drawT("loading…", fSmall, x, y, w, 16, theme.faint)
  elif detail.headlines.len == 0: drawT("no articles", fSmall, x, y, w, 16, theme.faint)
  elif inside == 0: drawT("no headlines in this period (timeline below)", fSmall, x, y, w, 16, theme.faint)
  else:
    for headline in detail.headlines:
      if not inRange(headline.publishedAt, nowT, tlRange): continue
      if y + 52 > winH - 52: break                    # the gear sits bottom right
      drawT(headline.title, fBody, x, y, w, 34, theme.text)
      drawT(headline.domain & " · " & ago(headline.publishedAt), fSmall, x, y + 34, w, 16, theme.faint)
      hits.add Hit(r: rect(x, y, w, 50), kind: hkUrl, url: headline.url)
      y += 56

proc plainText(text: string): string =
  ## A feed description as plain text: tags removed, a few entities decoded, white space collapsed.
  var tag = false
  var raw = newStringOfCap(text.len)
  for ch in text:
    if ch == '<': tag = true; raw.add ' '
    elif ch == '>': tag = false
    elif not tag: raw.add ch
  raw = raw.multiReplace(("&nbsp;", " "), ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"),
                         ("&gt;", ">"), ("&hellip;", "…"), ("&#8230;", "…"), ("&#8217;", "’"), ("&#8211;", "–"))
  result = strutils.splitWhitespace(raw).join(" ")

proc drawHeadlineCard() =
  ## The description (and lead image) of the headline under the mouse, on a card left of the panel; fades in.
  imgFading = false
  if hlUrl.len == 0 or selected < 0 or pathOn or panelE < 0.98: return
  var headline: Headline
  var found = false
  for h in detail.headlines:
    if h.url == hlUrl:
      headline = h
      found = true
      break
  if not found: return
  let body = plainText(headline.teaser)
  var imgState = 0                                        # 0 none, 1 on its way, 2 loaded
  if ImagesSupported and headline.imageUrl.len > 0:
    let imagePath = imgPath.getOrDefault(headline.imageUrl, "-")
    if imagePath == "-":
      imgPath[headline.imageUrl] = "?"
      sendCmd(Cmd(kind: ckImage, url: headline.imageUrl))
      imgState = 1
    elif imagePath == "?": imgState = 1
    elif imagePath.len > 0:
      if imageHas(headline.imageUrl) or imageLoad(headline.imageUrl, imagePath, ImgW, ImgH): imgState = 2
      else: imgPath[headline.imageUrl] = ""
  if body.len == 0 and imgState == 0: return
  var rowTop = topH
  for h in hits:
    if h.kind == hkUrl and h.url == hlUrl: rowTop = h.r.top
  let fade = clamp(float32(nowMs() - hlStart) / HlFadeMs, 0'f32, 1'f32)
  let inner = HlCardW - 28
  let perLine = max(10, int(inner / (12.5'f32 * 0.52'f32)))
  let lines = if body.len > 0: min(9, (body.runeLen + perLine - 1) div perLine) else: 0
  let titleLines = min(2, (headline.title.runeLen + perLine - 1) div perLine)
  let topPad = if imgState > 0: 8 + ImgH + 12 else: 14'f32
  let h = topPad + 18 * float32(titleLines) + 8 + (if lines > 0: 17 * float32(lines) + 8 else: 0'f32) + 16 + 12
  let x = winW - panelW * panelE - HlCardW - 14 + (1 - fade) * 10          # slides a little towards the panel
  let y = clamp(rowTop - 6, topH, max(topH, winH - botH - h))
  let card = rect(x, y, HlCardW, h)
  fill(rect(x - 3, y - 3, HlCardW + 6, h + 8), 16, withAlpha(rgb(0x000000), 0.10'f32 * fade))
  fill(card, 12, withAlpha(theme.tipBg, fade))
  stroke(card, 12, 1, withAlpha(theme.tipBorder, fade))
  if imgState > 0:
    fill(rect(x + 8, y + 8, ImgW, ImgH), 8, withAlpha(theme.dim, 0.10'f32 * fade))      # the place of the picture while it loads
    if imgState == 2:
      if headline.imageUrl notin imgFadeStart: imgFadeStart[headline.imageUrl] = nowMs()
      let imageFade = clamp(float32(nowMs() - imgFadeStart[headline.imageUrl]) / 240, 0'f32, 1'f32)
      if imageFade < 1: imgFading = true
      imageDraw(headline.imageUrl, x + 8, y + 8, ImgW, ImgH, 8, fade * imageFade)
  var cy = y + topPad
  drawT(headline.title, fHead, x + 14, cy, inner, 18.0 * float32(titleLines) + 2, withAlpha(theme.text, fade))
  cy += 18 * float32(titleLines) + 8
  if lines > 0:
    drawT(clip(body, perLine * lines), fBody, x + 14, cy, inner, 17 * float32(lines) + 2, withAlpha(theme.dim, fade))
    cy += 17 * float32(lines) + 8
  drawT(headline.domain & " · " & ago(headline.publishedAt), fSmall, x + 14, cy, inner, 16, withAlpha(theme.faint, fade))

const tlPresets = ["24 h", "7 d", "30 d", "All"]

proc tlGeometry(): tuple[x0, y0, x1, y1, bx0, bw, by0, bh: float32] =
  ## The strip (card) and its bar area, bottom of the middle.
  let x0 = 18 + ListW + 40
  let x1 = plotRightNow() - 24
  let y1 = winH - botH - 8
  let y0 = y1 - 84
  (x0, y0, x1, y1, x0 + 14, x1 - x0 - 28, y0 + 30, 28'f32)

proc timelineVisible(): bool =
  let strip = tlGeometry()
  selected >= 0 and selected < g.n and not pathOn and not helpOn and strip.x1 - strip.x0 >= 260

proc inTimelineBars(x, y: float32): bool =
  if not timelineVisible(): return false
  let strip = tlGeometry()
  x >= strip.bx0 - 10 and x <= strip.bx0 + strip.bw + 10 and y >= strip.by0 - 8 and y <= strip.by0 + strip.bh + 10

proc stepTimeline(): bool =
  ## The ends of the range glide to their targets (at once while the mouse drags them).
  let tmin = float32(tlRange.ageMin)
  let tmax = float32(tlRange.ageMax)
  if drag == dgTime:
    tlShMin = tmin; tlShMax = tmax
    return false
  if abs(tlShMin - tmin) > 0.01 or abs(tlShMax - tmax) > 0.01:
    tlShMin += (tmin - tlShMin) * 0.32'f32
    tlShMax += (tmax - tlShMax) * 0.32'f32
    return true
  tlShMin = tmin; tlShMax = tmax

proc drawTimeline() =
  ## The strip with the articles per day of the selected entity: the period of the headlines is set by dragging the
  ## ends, moving the band, drawing a new one, or by a preset chip. Everything outside the band is dimmed.
  if not timelineVisible(): return
  let strip = tlGeometry()
  let n = tlDays
  let now = getTime().toUnix
  let nodeColor = theme.node[g.info[selected].kind]
  let card = rect(strip.x0, strip.y0, strip.x1 - strip.x0, strip.y1 - strip.y0)
  fill(card, 12, withAlpha(theme.panel, 0.82'f32))
  stroke(card, 12, 1, withAlpha(theme.panelBorder, 0.9'f32))
  let loaded = detail.kind == umDetail and detail.perDay.len >= n
  # header: the period and how many headlines it holds, the presets on the right
  let full = tlRange.isFull(n)
  var head = "TIMELINE  ·  " & rangeLabel(tlRange, n, now)
  let hoverAge0 = if mouseX >= strip.bx0 and mouseX <= strip.bx0 + strip.bw and mouseY >= strip.by0 - 8 and mouseY <= strip.by0 + strip.bh + 10 and drag != dgTime:
                    dayAt(mouseX, strip.bx0, strip.bw, n) else: -1
  if loaded and hoverAge0 >= 0:                           # the day under the mouse replaces the count
    let count = detail.perDay[hoverAge0]
    head = dayLabel(hoverAge0, now) & "  ·  " & $count & (if count == 1: " article" else: " articles")
  elif loaded:
    let inside = headlinesInRange(now)
    head.add "  ·  " & $inside & (if inside != detail.headlines.len: " of " & $detail.headlines.len else: "") & " headlines"
  else: head.add "  ·  loading…"
  drawT(head, fSmall, strip.x0 + 14, strip.y0 + 9, strip.x1 - strip.x0 - 260, 16, theme.faint)
  var cardWidth = 0'f32
  for lbl in tlPresets: cardWidth += approxW(lbl, 11) + 36
  var cx = strip.x1 - 12 - cardWidth
  for k, lbl in tlPresets:
    let on = if full: k == 3 else: k < 3 and tlRange == presetRange(k, n)        # a full range lights All only
    cx += chip(cx, strip.y0 + 6, lbl, nodeColor, on, hkPreset, k) + 6
  # bars: the oldest day on the left, today on the right
  var maxC = 1'i32
  if loaded:
    for barAlpha in 0 ..< n: maxC = max(maxC, detail.perDay[barAlpha])
  let colW = strip.bw / float32(n)
  let hover = mouseX >= strip.bx0 and mouseX <= strip.bx0 + strip.bw and mouseY >= strip.by0 - 8 and mouseY <= strip.by0 + strip.bh + 10
  let hoverAge = if hover: dayAt(mouseX, strip.bx0, strip.bw, n) else: -1
  let left = strip.bx0 + (float32(n - 1) - tlShMax) * colW
  let right = strip.bx0 + (float32(n) - tlShMin) * colW
  fill(rect(left, strip.by0 - 4, right - left, strip.bh + 8), 6, withAlpha(nodeColor, 0.12'f32))
  for i in 0 ..< n:
    let age = n - 1 - i
    let inside = inRange(now - int64(age) * 86400, now, tlRange)
    let count = if loaded: detail.perDay[age] else: 0'i32
    let bh = if not loaded: 4 + float32((i * 7 + 3) mod 9) * 2
             elif count == 0: 2'f32
             else: max(4'f32, strip.bh * sqrt(float32(count) / float32(maxC)))
    let barAlpha = if not loaded: 0.10'f32 elif count == 0: (if inside: 0.35'f32 else: 0.12'f32) elif inside: 0.9'f32 else: 0.28'f32
    fill(rect(strip.bx0 + float32(i) * colW + 1, strip.by0 + strip.bh - bh, max(1.5'f32, colW - 2), bh), 1.5,
         withAlpha(if loaded and count > 0: nodeColor else: theme.dim, if age == hoverAge: min(1'f32, barAlpha + 0.25'f32) else: barAlpha))
  # the two ends of the band
  for xe in [left, right]:
    fill(rect(xe - 2, strip.by0 - 6, 4, strip.bh + 12), 2, withAlpha(nodeColor, 0.95'f32))
    fill(rect(xe - 0.75, strip.by0 + strip.bh / 2 - 5, 1.5, 10), 0, withAlpha(theme.panel, 0.9'f32))
  drawT(dayLabel(n - 1, now), fSmall, strip.bx0, strip.y1 - 22, 120, 14, theme.faint)
  drawT("today", fRight, strip.bx0 + strip.bw - 120, strip.y1 - 22, 120, 14, theme.faint)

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
  if g.simN < g.n and not egoMode:
    drawT("simulating the strongest " & $g.simN & " of " & $g.n & " · zoom " & formatFloat(zoom, ffDecimal, 2) & (if showDetail: " · the rest is shown (D)" else: " · D: show the rest"), fSmall, 124, 1, 700, 16, theme.faint)
  if g.n == 0:
    drawT(if status.startsWith("Starting"): "Loading…" else: "Nothing to show yet", fTitle, 0, winH / 2 - 14, plotRight(), 28, theme.faint)
  # legend
  var listX = 18'f32
  let listY = winH - 36
  for entityType in EntityType:
    listX += chip(listX, listY, $(ord(entityType) + 1) & " " & typeNames[entityType], theme.node[entityType], typeOn[entityType], hkType, ord(entityType)) + 6
  listX += 14
  for k in RelKind:
    if k == rkWrote and not typeOn[etAuthor]: continue    # only with the authors (6)
    if egoMode:                                           # the list view shows every kind: a plain key, no filter
      fill(rect(listX, listY + 10, 16, 2.5), 0, theme.rel[k])
      drawT(relLabels[k], fSmall, listX + 22, listY + 3, 120, 16, theme.faint)
      listX += 30 + approxW(relLabels[k], 11)
    else: listX += chip(listX, listY, relLabels[k], theme.rel[k], relOn[k], hkRel, ord(k)) + 6
  if selected >= 0:
    let fadeAge = float32(nowMs() - panelFadeStart)
    let leaving = panelOutSel >= 0 and panelOutSel < g.n and fadeAge < PanelOutMs
    if pathOn: drawChain()
    elif leaving:                                       # still the old entity, fading out
      let keep = selected
      let keepDetail = detail
      selected = panelOutSel
      detail = panelOutDetail
      drawPanel()
      selected = keep
      detail = keepDetail
    else: drawPanel()
    let cover = if leaving: fadeAge / PanelOutMs
                else: 1 - clamp((fadeAge - (if panelOutSel >= 0: PanelOutMs else: 0'f32)) / PanelInMs, 0'f32, 1'f32)
    if cover > 0.01 and panelE > 0.98:                  # the panel colour over the content: 0 = visible, 1 = gone
      fill(rect(winW - panelW + 1, topH - 8, panelW - 1, winH - topH + 8), 0, withAlpha(theme.panel, panelAlpha() * min(1'f32, cover * cover * (3 - 2 * cover))))
  elif panelE > 0.004 and panelHold >= 0 and panelHold < g.n:      # sliding out
    let keep = selected
    selected = panelHold
    drawPanel()
    selected = keep
  elif hover >= 0 and drag == dgNone: drawTooltip()
  if selected >= 0 and hover >= 0 and hover != selected and drag == dgNone and mouseX < winW - panelW: drawTooltip()
  if hoverCluster >= 0 and hoverCluster < g.clusterTop.len and hover < 0 and drag == dgNone and clustersOn:
    drawClusterTip(hoverCluster)
  drawTimeline()
  drawHeadlineCard()
  drawGear()
  drawHelpButton()
  drawThemeButton()
  drawLimitStepper()
  drawBadges()
  drawHelp()
  lap(5)
  if not endFrame(): requestRedraw()                   # the target was lost: draw again on a new one
  lap(9)
  paintTicks += nowMs() - t0
  inc paintCount
  if traceOn and paintCount mod 60 == 0:
    var parts = ""
    for k in 0 .. lapNames.high: parts.add " " & lapNames[k] & "=" & formatFloat(lapSum[k] / float(paintCount), ffDecimal, 1)
    stage("paint avg " & formatFloat(paintTicks.float / paintCount.float, ffDecimal, 1) & " ms over " & $paintCount & " frames:" & parts)

proc stepPanel(): bool =
  ## The panel glides in and out; a different entity fades its content in. True while something still moves.
  let target = if selected >= 0: 1'f32 else: 0'f32
  if selected >= 0: panelHold = selected
  if abs(target - panelE) > 0.004:
    panelE += (target - panelE) * 0.22'f32
    result = true
  else: panelE = target
  if panelE == 0: panelHold = -1
  if selected >= 0 and float32(nowMs() - panelFadeStart) < PanelOutMs + PanelInMs: result = true
  if hlUrl.len > 0 and float32(nowMs() - hlStart) < HlFadeMs: result = true

proc appRender*() =
  ## One frame: the layout advances (when it is moving), the view glides, the window is painted; while something still
  ## moves the next frame is requested.
  if simRunning:
    let now = getTime().toUnix
    lap(-1)
    var more = g.tick(now)
    if more and g.n < 600: more = g.tick(now)           # small graphs settle at twice the speed
    if autoFit and (g.ticks mod 6 == 0 or not more): fitView()
    elif followSel and (g.ticks mod 6 == 0 or not more): focusView()
    if not more: stopSim()
    lap(8)
  let animating = stepAnim() or stepPanel()
  paint()
  let helpTarget = if helpOn: 1'f32 else: 0'f32
  var helpMoving = false
  if abs(helpTarget - helpE) > 0.01:
    helpE += (helpTarget - helpE) * 0.28'f32
    helpMoving = true
  else: helpE = helpTarget
  let animating2 = (egoMode and egoAnimating) or imgFading or helpMoving or stepTimeline()
  let pulsing = pathOn and nowMs() - pathStart < PulseMs     # the light pulses of a new path; afterwards nothing moves
  if (simRunning or animating or animating2 or pulsing) and not frameOccluded(): requestRedraw()

# ---- messages -------------------------------------------------------------------------------------------------------
proc appUiMsg*() =
  ## The worker has posted something (platform.postUi): take it all.
  while true:
    let (ok, m) = pollUi()
    if not ok: break
    if traceOn: stage("worker msg " & $m.kind)
    case m.kind
    of umSnapshot:
      g.setSnapshot(m.snap)
      if traceOn: stage("setSnapshot done")
      lastSnapshotAt = getTime().toUnix
      snapArticles = m.snap.articles
      snapPending = m.snap.pending
      hover = -1
      selected = -1
      hoverCluster = -1
      clusterSel = -1                                    # the picked topic survives by its key (cluster ids are renumbered)
      if clusterSelKey >= 0:
        for cluster in 0 ..< g.clusterKey.len:
          if g.clusterKey[cluster] == clusterSelKey: clusterSel = cluster
        if clusterSel < 0: clusterSelKey = -1
      idIndex = initTable[int64, int32](g.n)
      for i in 0 ..< g.n: idIndex[g.info[i].id] = int32(i)
      if hoverId >= 0:                                 # the selection and the hover survive a new snapshot by id
        hover = int(idIndex.getOrDefault(hoverId, -1))
        if hover < 0: hoverId = -1
      if selectedId >= 0:
        selected = int(idIndex.getOrDefault(selectedId, -1))
        if selected < 0: selectedId = -1
      rebuildShown()
      updateRadii()
      reroutePath()                                      # an active chain is searched again in the new graph
      labelName.setLen(g.n); labelLen.setLen(g.n); nameLow.setLen(g.n)
      for i in 0 ..< g.n:
        nameLow[i] = foldName(g.info[i].name)
        labelName[i] = clip(g.info[i].name, 34)
        labelLen[i] = float32(labelName[i].runeLen)
      novel = novelLinks(g.info, g.edges, getTime().toUnix - 48 * 3600)
      merges = m.snap.merges
      blockedIds = m.snap.blockedIds
      blockedNames = m.snap.blockedNames
      hiddenNow.clear()
      if merges.len == 0: mergesOn = false
      var heats: seq[float32]
      for i in 0 ..< g.n: heats.add g.info[i].heat
      heats.sort()
      hot = max(2'f32, if heats.len > 0: heats[heats.len * 9 div 10] else: 0'f32)
      if autoFit: fitView(firstSnapshot)
      elif followSel: focusView()
      firstSnapshot = false
      startSim()
      if traceOn: stage("snapshot " & $g.n & " nodes")
    of umStatus: status = m.text
    of umDetail:
      if m.entityId == selectedId: detail = m
    of umImage:
      imgPath[m.imageUrl] = m.imagePath
      requestRedraw()
    of umWatch:
      let oldTop = if watchEvents.len > 0: watchEvents[0].row else: 0'i64
      watched = toHashSet(m.watched)
      watchEvents = m.events
      if not watchOn: watchSeenRow = m.seenRow
      if watchKnown and watchEvents.len > 0 and watchEvents[0].row > oldTop and watchEvents[0].row > watchSeenRow:
        status = "★ " & eventText(watchEvents[0])
        requestAttention()
      watchKnown = true
    of umPath:
      if pathOn and m.pathIds == pathIds:                 # an answer to an older search is dropped
        chainHops = m.hops
        chainCounts = m.hopCount
        chainLoaded = true
        rebuildChain()
  requestRedraw()

proc hitTest(x, y: float32): int =
  for k in countdown(hits.len - 1, 0):
    let rect = hits[k].r
    if x >= rect.left and x <= rect.right and y >= rect.top and y <= rect.bottom: return k
  -1

proc nodeAt(x, y: float32): int =
  if egoMode: return -1
  if g.n == 0 or (selected >= 0 and x > winW - panelW) or y > winH - botH + 10 or y < topH - 20: return -1
  g.pick(wxOf(x), wyOf(y), HoverSlackPx / zoom, if vis.len == g.n: vis else: shown)   # only labelled nodes are drawn

proc toggleType(entityType: int) =
  typeOn[EntityType(entityType)] = not typeOn[EntityType(entityType)]
  if EntityType(entityType) == etAuthor:                           # the authors are only in the snapshot while they are shown
    sendCmd(Cmd(kind: ckAuthors, value: ord(typeOn[etAuthor])))
    status = if typeOn[etAuthor]: "Loading the authors of the articles…" else: "Authors hidden (6)"
  saveViewNow()
  rebuildShown()
  if selected >= 0 and not shown[selected]: select(-1)
  reroutePath()                                          # the chain may not cross hidden types
  hover = -1
  requestRedraw()

proc toggleRel(k: int) =
  relOn[RelKind(k)] = not relOn[RelKind(k)]
  linksDirty = true
  saveViewNow()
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
  let limitBox = limitGeometry()
  if cx >= limitBox.left and cx <= limitBox.right and cy >= limitBox.top and cy <= limitBox.bottom:      # the wheel over the entity count
    stepShown(if notches > 0: 1 else: -1)
    return
  if egoMode:
    if cx < ListW + 40: listTop = max(0, listTop - int(notches) * 3)
    requestRedraw()
    return
  let newZoom = clamp(zoom * pow(1.18'f32, notches), MinZoom, MaxZoom)
  panX = cx - (cx - panX) * newZoom / zoom
  panY = cy - (cy - panY) * newZoom / zoom
  zoom = newZoom
  autoFit = false
  followSel = false
  animView = false
  updateRadii()
  requestRedraw()

proc appWantsText*(): bool = egoMode and searchOn

proc appChar*(codepoint: int) =
  ## A typed character (platform text input). '/' opens the search of the list.
  if not egoMode: return
  if searchOn:
    if codepoint >= 32 and codepoint != 127 and not (codepoint >= 0xD800 and codepoint <= 0xDFFF):
      searchText.add Rune(codepoint).toUTF8
      listTop = 0
      requestRedraw()
  elif codepoint == int('/'):
    searchOn = true
    requestRedraw()

proc appKey*(k: Key) =
  if helpOn:                                              # the help window: any of its keys closes it
    if k in [kEscape, kHelp, kEnter, kBackspace]:
      helpOn = false
      requestRedraw()
    return
  if k == kHelp and not (egoMode and searchOn):
    helpOn = true
    requestRedraw()
    return
  if egoMode and k in [kUp, kDown, kPgUp, kPgDn]:           # walk through the list: the selection follows
    if listRows.len > 0:
      let step = case k
        of kUp: -1
        of kDown: 1
        of kPgUp: -max(1, listFit - 1)
        else: max(1, listFit - 1)
      let nxt = stepRow(listRows, selected, step)
      if nxt >= 0 and nxt != selected: select(nxt)
    requestRedraw()
    return
  if egoMode and searchOn:                                # the search field has the keyboard: letters are text
    case k
    of kEscape:
      if searchText.len > 0: searchText = ""
      else: searchOn = false
      listTop = 0
    of kBackspace:
      if searchText.len > 0:
        searchText.setLen(searchText.len - 1)
        while searchText.len > 0 and (searchText[^1].ord and 0xC0) == 0x80: searchText.setLen(searchText.len - 1)   # a whole rune
        listTop = 0
      else: searchOn = false
    of kEnter:
      searchOn = false
      if searchFirst >= 0 and searchFirst < g.n: select(searchFirst)
    else: discard
    requestRedraw()
    return
  case k
  of kType1 .. kType6: toggleType(ord(k) - ord(kType1))
  of kHome:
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
    if nodeLimit >= nodeSteps[nodeSteps.high]: setNodeLimit(nodeSteps[0])             # one step more, round to the smallest
    else: stepNodeLimit(1)
  of kT: setThemeMode(themeMode + 1)
  of kA: setListOrder(if listOrder == loRank: loRise else: loRank)
  of kW:
    if selected >= 0: toggleWatch(selected)
    else: status = "Select an entity to watch it (W)"; requestRedraw()
  of kHelp: discard
  of kV:
    egoMode = not egoMode
    hover = -1; hoverCluster = -1
    status = if egoMode: "List and neighbourhood (V: full graph)" else: "Full graph (V: list)"
    if not egoMode:
      vis.setLen(0)
      startSim(0.08)
    else: stopSim()
    requestRedraw()
  of kK:
    collapseOn = not collapseOn
    hover = -1; hoverCluster = -1
    status = if collapseOn: "Topics collapse when zoomed out (K)" else: "Topics stay open (K)"
    requestRedraw()
  of kD:
    showDetail = not showDetail
    requestRedraw()
  of kL:
    density = (if density < 0.5: 0.6'f32 elif density < 0.8: 1'f32 elif density < 1.2: 1.6'f32 elif density < 1.9: 2.4'f32 else: 0.35'f32)
    status = "Label density " & formatFloat(density, ffDecimal, 2) & " (L)"
    requestRedraw()
  of kE:
    edgeTheta = (if edgeTheta < 0.1: 0.15'f32 elif edgeTheta < 0.2: 0.3'f32 elif edgeTheta < 0.4: 0.6'f32 else: PruneTheta)
    status = "Edges from weight " & formatFloat(edgeTheta, ffDecimal, 2) & " (E)"
    linksDirty = true
    requestRedraw()
  of kM:
    minMentions = (if minMentions < 2: 2'i32 elif minMentions < 3: 3'i32 elif minMentions < 5: 5'i32 else: 1'i32)
    status = "Entities with at least " & $minMentions & " mentions (M)"
    rebuildShown()
    if selected >= 0 and not shown[selected]: select(-1)
    reroutePath()
    hover = -1
    requestRedraw()
  of kG:
    if glassAvailable: applyGlass(not glassOn)
    else: status = "Frosted glass is not available (needs Windows transparency effects)"; requestRedraw()
  of kC:
    clustersOn = not clustersOn
    hoverCluster = -1
    clusterSel = -1; clusterSelKey = -1
    requestRedraw()
  of kBackspace: goBack()
  of kEscape:
    if watchOn or linksOn or mergesOn: closeDrops()
    elif pathOn:                                            # first Esc: back from the chain to the selected entity
      clearPath()
      focusView()
      requestRedraw()
    elif clusterSel >= 0:                                 # the first Esc only leaves the cluster focus (and fits the view)
      clusterSel = -1; clusterSelKey = -1
      autoFit = true
      fitView()
      requestRedraw()
    else: select(-1)
  of kPlus: appWheel(1, plotRight() / 2, (winH + topH) / 2, false)
  of kMinus: appWheel(-1, plotRight() / 2, (winH + topH) / 2, false)
  of kEnter, kNone, kUp, kDown, kPgUp, kPgDn: discard

proc appMouseMove*(x, y: float32, leftDown: bool) =
  mouseX = x
  mouseY = y
  if leftDown and drag == dgTime:
    let strip = tlGeometry()
    tlRange = dragRange(tlMode, tlAnchor, dayAt(x, strip.bx0, strip.bw, tlDays), tlR0, tlDays)
    requestRedraw()
  elif leftDown and drag != dgNone:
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
    let hk0 = hitTest(mouseX, mouseY)
    let hh = if hk0 >= 0: ord(hits[hk0].kind) * 1_000_000 + hits[hk0].idx else: -1
    if hh != hoverHit:                                     # the thing under the mouse changed: repaint its highlight
      hoverHit = hh
      requestRedraw()
    let url = if hk0 >= 0 and hits[hk0].kind == hkUrl: hits[hk0].url else: ""
    if url != hlUrl:
      hlUrl = url
      hlStart = nowMs()
      requestRedraw()
    let nodeUnderMouse = if hitTest(mouseX, mouseY) >= 0: -1 else: nodeAt(mouseX, mouseY)
    var onEnd = false
    if inTimelineBars(mouseX, mouseY):
      let strip = tlGeometry()
      onEnd = grabMode(mouseX, strip.bx0, strip.bw, tlDays, tlRange) in [dmLeft, dmRight]
    setHandCursor(hk0 >= 0 or nodeUnderMouse >= 0 or onEnd)                     # everything that can be clicked: the pointing hand
    let hc = if nodeUnderMouse >= 0 or hitTest(mouseX, mouseY) >= 0: -1 else: clusterAt(mouseX, mouseY)
    if nodeUnderMouse != hover or nodeUnderMouse >= 0 or hc != hoverCluster:
      hover = nodeUnderMouse
      hoverId = if nodeUnderMouse >= 0: g.info[nodeUnderMouse].id else: -1
      hoverCluster = hc
      requestRedraw()

proc appMouseLeave*() =
  setHandCursor(false)
  if hlUrl.len > 0:
    hlUrl = ""
    requestRedraw()
  if hover >= 0 or hoverCluster >= 0:
    hover = -1
    hoverId = -1
    hoverCluster = -1
    requestRedraw()

proc appMouseDown*(x, y: float32) =
  mouseX = x
  mouseY = y
  downX = x; downY = y
  moved = false
  if helpOn:
    drag = dgNone
    return
  let hk = hitTest(x, y)
  if hk >= 0 or (selected >= 0 and x > winW - panelW): drag = dgNone      # the panel is not the background
  elif inTimelineBars(x, y):
    let strip = tlGeometry()
    drag = dgTime
    tlMode = grabMode(x, strip.bx0, strip.bw, tlDays, tlRange)
    tlAnchor = dayAt(x, strip.bx0, strip.bw, tlDays)
    tlR0 = tlRange
    if tlMode == dmNew: tlRange = TimeRange(ageMin: tlAnchor, ageMax: tlAnchor)        # a click on a day: just that day
    requestRedraw()
  else:
    let n = nodeAt(x, y)
    if n >= 0:
      drag = dgNode
      dragNode = n
      g.pinned[n] = true
    else: drag = dgPan

proc appMouseUp*(x, y: float32, ctrl = false) =
  ## ctrl: Ctrl was held. Ctrl+click on a second node searches the strongest chain from the selected one to it.
  mouseX = x
  mouseY = y
  if helpOn:                                              # a click anywhere closes the help window
    helpOn = false
    drag = dgNone
    requestRedraw()
    return
  searchOn = false
  if (watchOn or linksOn or mergesOn) and drag in [dgNone, dgPan] and not moved:   # an open list takes the click
    let k = hitTest(x, y)
    if k < 0 or hits[k].kind notin [hkWatch, hkWatchItem, hkLinks, hkLinkItem, hkMerges, hkMergeYes, hkMergeNo]:
      closeDrops()
      drag = dgNone
      requestRedraw()
      return
  let was = drag
  drag = dgNone
  if was == dgNode:
    g.pinned[dragNode] = false
    if moved:
      g.kick(0.25)
      simRunning = not frozen
    elif dragNode < g.n:
      if ctrl and selected >= 0 and selected < g.n and dragNode != selected: computePath(selected, dragNode, true)
      else: select(dragNode)
  elif was == dgPan:
    if not moved and pathOn:                              # a click into the empty: leave the chain, keep the selection
      clearPath()
      focusView()
    elif not moved:
      let wasOverview = overviewMode()
      let cluster = clusterAt(x, y)
      if cluster >= 0:                                        # a click on a bubble: focus the topic (again: leave it)
        clusterSel = if cluster == clusterSel: -1 else: cluster
        clusterSelKey = if clusterSel >= 0: g.clusterKey[cluster] else: -1
        if wasOverview and clusterSel >= 0: zoomToCluster(cluster)
      else:
        clusterSel = -1; clusterSelKey = -1
        select(-1)
  else:
    let k = hitTest(x, y)
    if k >= 0:
      let hit = hits[k]
      case hit.kind
      of hkType: toggleType(hit.idx)
      of hkRel: toggleRel(hit.idx)
      of hkSearch: searchOn = true
      of hkClear:
        searchText = ""
        searchOn = true
        listTop = 0
      of hkNode:
        if hit.idx < g.n:
          if not shown[hit.idx]: toggleType(ord(g.info[hit.idx].kind))
          select(hit.idx)
      of hkUrl: openUrl(hit.url)
      of hkBack: goBack()
      of hkCrumb: gotoCrumb(hit.idx)
      of hkGear: openSettings()
      of hkHelp:
        helpOn = true
      of hkTheme: setThemeMode(themeMode + 1)
      of hkOrder: setListOrder(ListOrder(hit.idx))
      of hkStar: toggleWatch(hit.idx)
      of hkWatch: openWatch(not watchOn)
      of hkWatchItem: openUrl(hit.url)
      of hkLinks:
        let was = linksOn
        closeDrops()
        linksOn = not was
      of hkLinkItem:                                     # the pair as a chain: both, the link and its article
        closeDrops()
        if hit.idx < g.edges.len:
          let edge = g.edges[hit.idx]
          select(int(edge.a))
          computePath(int(edge.a), int(edge.b), true)
      of hkMerges:
        let was = mergesOn
        closeDrops()
        mergesOn = not was
      of hkMergeYes: answerMerge(hit.idx, true)
      of hkTypeEdit: typeEditOn = not typeEditOn
      of hkSetType:
        if selected >= 0 and selected < g.n and EntityType(hit.idx) != g.info[selected].kind:
          g.info[selected].kind = EntityType(hit.idx)        # at once; the next snapshot agrees
          sendCmd(Cmd(kind: ckSetType, entityId: g.info[selected].id, value: hit.idx))
          status = g.info[selected].name & " is now " & typeNames[EntityType(hit.idx)]
          if not typeOn[EntityType(hit.idx)]: status.add " (switched off: " & $(hit.idx + 1) & ")"
          typeEditOn = false
          rebuildShown()
      of hkBlock:
        if hit.idx >= 0 and hit.idx < g.n:
          let name = g.info[hit.idx].name
          hiddenNow.incl g.info[hit.idx].id
          sendCmd(Cmd(kind: ckBlock, entityId: g.info[hit.idx].id, value: 1))
          typeEditOn = false
          select(-1)
          rebuildShown()
          status = name & " is hidden - type its name into the search to show it again"
      of hkUnblock:
        if hit.idx < blockedIds.len:
          sendCmd(Cmd(kind: ckBlock, entityId: blockedIds[hit.idx], value: 0))
          status = blockedNames[hit.idx] & " is shown again"
          blockedIds.delete(hit.idx)
          blockedNames.delete(hit.idx)
      of hkMergeNo: answerMerge(hit.idx, false)
      of hkNew:
        newOnly = not newOnly
        listDirty = true
        listTop = 0
        status = if newOnly: "List: only what is new since the window was last closed" else: "List: all entities"
      of hkLimit: stepShown(if hit.idx == 0: -1 else: 1)
      of hkPreset:
        tlRange = presetRange(hit.idx, tlDays)
  requestRedraw()

proc appDblClick*(x, y: float32) =
  if inTimelineBars(x, y):                                # a double click on the timeline: all days
    tlRange = fullRange(tlDays)
    requestRedraw()
    return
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
  tlDays = clamp(settings.maxAgeDays, 7, 60)
  tlRange = fullRange(tlDays)
  tlShMin = 0; tlShMax = float32(tlDays - 1)
  themeMode = settings.theme
  newSince = settings.seenUntil
  if settings.viewSaved:                                  # the chips and the list order of the last session
    for entityType in EntityType: typeOn[entityType] = typeNames[entityType] in settings.types
    for k in RelKind: relOn[k] = relNames[k] in settings.rels
    listOrder = if settings.listRise: loRise else: loRank
  gGetTheme = proc (): int {.nimcall.} = themeMode
  gSetTheme = proc (mode: int) {.nimcall.} = setThemeMode(mode)
  gIsDark = proc (): bool {.nimcall.} = isDark
  applyTheme()
  ai = loadAi()
  discard setGlass(glassOn)
  g.seed = loadLayout(layoutPath())
  startWorker(typeOn[etAuthor])
  setTimer(TimerHour, 3_600_000)

proc appShutdown*() =
  saveGlass(glassOn, userAlpha().float)
  g.saveLayout(layoutPath())
  saveSeenUntil(getTime().toUnix)
  stopWorker()
