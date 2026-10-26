## EchoChamber - how differently do publishers cover the same story? The platform-neutral application: state, layout,
## input handling and drawing (through `gfx`), shared by the Windows (Win32 + Direct2D) and Linux (GTK 4 + Cairo/Pango)
## window code. Coordinates are logical pixels; the window code converts DPI and feeds events in through the `app*`
## procs below and gets redrawn through `platform.requestRedraw`.
##   left : stories (the same event from >= 2 publishers) with a sceptical..optimistic scale, most divided first
##   right: the selected story - most sceptical vs. most optimistic article, differing wording, every article
import std/[unicode, strutils, times, os, tables, algorithm, math]
import ./[uitypes, model, worker, contrast, habits, config, aiclient, usage, aititles, feedlist, feedcheck, daemonlink]
import gfx, platform

const
  marginX = 24'f32
  headerH = 78'f32
  footerH = 34'f32
  listW = 400'f32
  wheelStep = 70'f32
  sortW = 190'f32               # width of the sort control, top right; the AI usage sits left of it

type Theme = object
  ## glass look as in Newsboard: `tint` is the translucent window surface (the blurred desktop shows through), the
  ## cards are white glass on it with a rim, a light top edge (`specular`) and a soft shadow.
  bg, tint, panel, glassHover, glassBorder, specular, shadow, accentSoft: Color
  grid, gridStrong, text, dim, faint, tipBg, tipBorder, accent, sceptic, optimist, pillText: Color

let
  darkTheme = Theme(bg: rgb(0x14181E), tint: rgb(0x14181E, 0.74), panel: rgb(0xFFFFFF, 0.07), glassHover: rgb(0xFFFFFF, 0.13),
    glassBorder: rgb(0xFFFFFF, 0.15), specular: rgb(0xFFFFFF, 0.30), shadow: rgb(0x000000, 0.10),
    accentSoft: rgb(0x6EA8FE, 0.32), grid: rgb(0xFFFFFF, 0.06),
    gridStrong: rgb(0xFFFFFF, 0.18), text: rgb(0xEEF0F5), dim: rgb(0x9BA4B5), faint: rgb(0x687083),
    tipBg: rgb(0x1B1F27, 0.95), tipBorder: rgb(0xFFFFFF, 0.15), accent: rgb(0x6EA8FE),
    sceptic: rgb(0xF28B82), optimist: rgb(0x81C995), pillText: rgb(0x1B1E25))
  lightTheme = Theme(bg: rgb(0xF3F5F9), tint: rgb(0xF3F5F9, 0.72), panel: rgb(0xFFFFFF, 0.55), glassHover: rgb(0xFFFFFF, 0.85),
    glassBorder: rgb(0x000000, 0.10), specular: rgb(0xFFFFFF, 0.95), shadow: rgb(0x000000, 0.05),
    accentSoft: rgb(0x2F6FE0, 0.20), grid: rgb(0x000000, 0.07),
    gridStrong: rgb(0x000000, 0.22), text: rgb(0x1B1E25), dim: rgb(0x4A5163), faint: rgb(0x8A92A3),
    tipBg: rgb(0xFFFFFF, 0.95), tipBorder: rgb(0x000000, 0.12), accent: rgb(0x2F6FE0),
    sceptic: rgb(0xC5221F), optimist: rgb(0x188038), pillText: rgb(0xFFFFFF))

var
  theme = darkTheme
  glassOn: bool                 # blur-behind active: the frame has an alpha channel and the window surface is translucent
  glassWanted = true            # the reader's choice (G); glassOn additionally needs the platform to accept blur-behind
  glassAlpha = -1'f32           # opacity of the window surface 0.25 .. 1, < 0 = the theme's default
  winW, winH = 0'f32            # client size in logical pixels
  pts: seq[Dot]
  mouseX, mouseY = -1'f32       # negative = outside the window
  hotK = (-1, -1, -1)           # (kind, idx, aux) of the click target under the mouse, to repaint only on change
  status = "Starting…"
  clusters: seq[ClusterInfo]
  clMembers: seq[seq[int32]]       # per cluster: indices into pts
  clOf: seq[int32]                 # per point: cluster index or -1
  idToIdx = initTable[string, int32]()
  storyTitles: Table[string, string]   # cluster id -> title written by the AI (titles.json)

var
  nativeOnModels*: proc (r: ModelsResult) {.nimcall.}             ## platform settings window: "Test connection" (AI) answered
  nativeOnFeedCheck*: proc (r: FeedCheckResult) {.nimcall.}       ## ... "Add feed" check answered
  nativeOnDaemonTest*: proc (reason: string) {.nimcall.}          ## ... external FeedDaemon test answered ("" = ok)

const
  aboutIconData = staticRead("about_icon.bgra")   # main_app_icon_1024_clean.png scaled to 256x256, premultiplied BGRA
  aboutIconSize = 256

proc addPoint(dot: Dot) =
  idToIdx[dot.id] = int32(pts.len)
  pts.add dot

proc rebuildClusterIndex() =
  clMembers.setLen clusters.len
  clOf.setLen pts.len
  for i in 0 ..< clOf.len: clOf[i] = -1
  for clusterIndex, cluster in clusters:
    clMembers[clusterIndex].setLen 0
    for id in cluster.memberIds:
      if idToIdx.hasKey(id):
        let i = idToIdx[id]
        clMembers[clusterIndex].add i
        clOf[i] = int32(clusterIndex)

proc ago(timestamp: int64): string =
  let seconds = max(0'i64, getTime().toUnix - timestamp)
  if seconds < 90: "just now"
  elif seconds < 3600: $(seconds div 60) & " min ago"
  elif seconds < 86400: $(seconds div 3600) & " h ago"
  else: $(seconds div 86400) & " d ago"

proc cut(text: string, n: int): string =
  if text.runeLen <= n: return text
  text.runeSubStr(0, n - 1) & "…"

# ---- drawing ------------------------------------------------------------------------------------
proc fillC(box: Box, color: Color) = fill(box, 0, color)

proc text(label: string, font: FontId, box: Box, color: Color) = drawText(label, font, box, color)

proc userAlpha(): float32 =
  if glassAlpha >= 0: glassAlpha else: theme.tint.a

proc saveGlassSoon() = setTimer(TimerSave, 800)

proc applyGlass() =
  ## Blur-behind on/off; the alpha mode of the frame can change, so the platform rebuilds its target.
  glassOn = glassAvailable and glassWanted and setGlass(true)
  if not glassWanted: discard setGlass(false)
  requestRedraw()

proc stepGlass(delta: int) =
  ## Ctrl+wheel: one notch = 0.05; changing it while the glass is off switches it on.
  if not glassAvailable: return
  glassAlpha = clamp(round((userAlpha() + float32(delta) * 0.05'f32) * 20) / 20, 0.25'f32, 1'f32)
  if not glassOn:
    glassWanted = true
    applyGlass()
  else: requestRedraw()
  saveGlassSoon()

proc glassCard(box: Box, rad: float32, hover = false) =
  ## A Newsboard glass card: soft shadow (three growing faint layers), glass fill, rim, light edge along the top.
  for layer in 0 .. 2:
    let layerGap = float32(layer) * 2.5'f32
    fill(Box(left: box.left - layerGap, top: box.top + 3 - layerGap, right: box.right + layerGap, bottom: box.bottom + 5 + layerGap), rad + layerGap, theme.shadow)
  fill(box, rad, if hover: theme.glassHover else: theme.panel)
  stroke(Box(left: box.left + 0.5, top: box.top + 0.5, right: box.right - 0.5, bottom: box.bottom - 0.5), rad, 1, theme.glassBorder)
  fillC(Box(left: box.left + rad, top: box.top + 1, right: box.right - rad, bottom: box.top + 2), theme.specular)

include ui/panels
include ui/storyview
include ui/dialogs

proc render() =
  let background = if glassOn: withA(theme.tint, userAlpha()) else: theme.bg   # translucent: the blurred desktop shows through
  if not beginFrame(background): return
  hits.setLen 0
  let whole = rect(0, 0, winW, winH)
  drawMenuButton()
  text("EchoChamber", fHead, rect(marginX + 28, 10, 300, 26), theme.text)
  text("How differently do publishers cover the same story?", fSmall, rect(marginX + 28, 36, 520, 16), theme.dim)
  let sortR = rect(winW - marginX - sortW, 14, sortW, 20)
  text("Sort: " & sortNames[ord(sortMode)] & "  ▾  (S)", fAxisR, rect(sortR.left, sortR.top + 2, sortR.right - sortR.left, 16),
       if hotIn(sortR): theme.accent else: theme.dim)
  addHit(sortR, whole, hkSort, 0)
  # what the dots in the list mean
  text("◀ sceptical", fAxisL, rect(marginX + 24, headerH - 20, 120, 16), theme.faint)
  text("optimistic ▶", fAxisR, rect(marginX + listW - 24 - 120, headerH - 20, 120, 16), theme.faint)
  drawUsage()
  drawList()
  drawDetail()
  drawerHitStart = hits.len
  if habitsOpen: drawHabits()
  if menuOpen: drawMenuPopup()
  if dialog != dlgNone:
    drawerHitStart = hits.len           # the dialog is modal: only its own targets count
    case dialog
    of dlgSettings: drawSettings()
    of dlgDebug: drawDebug()
    else: drawAbout()
  let panelHit = panelAt(mouseX, mouseY)
  if panelHit >= 0 and hits[panelHit].kind == hkDot and hits[panelHit].idx < pts.len: drawDotTip(hits[panelHit].idx)
  var nStories = 0
  for box in rows:
    if box.ci >= 0: inc nStories
  text(status, fAxisL, rect(marginX, winH - 26, max(100'f32, winW - marginX - 640), 16), theme.faint)
  text($pts.len & " articles · " & $nStories & " stories · ↑↓ select · S sort · H habits · " &
       (if glassAvailable: "G / Ctrl+wheel glass · " else: "") & "F5 refresh · right-click bookmark",
       fAxisR, rect(winW - marginX - 640, winH - 26, 640, 16), theme.faint)
  if not endFrame(): requestRedraw()

proc updateHot() =
  ## Repaints when the click target under the mouse changes (hover highlight), or continuously over a dot (tooltip follows).
  let panelHit = panelAt(mouseX, mouseY)
  let k = if panelHit >= 0: (ord(hits[panelHit].kind), hits[panelHit].idx, hits[panelHit].aux) else: (-1, -1, -1)
  if k != hotK or (panelHit >= 0 and hits[panelHit].kind == hkDot):
    hotK = k
    requestRedraw()

proc drainWorker() =
  while true:
    let (ok, message) = pollUi()
    if not ok: break
    case message.kind
    of umPoints:
      if message.replace:
        pts.setLen 0
        idToIdx.clear()
      for dot in message.points: addPoint dot
      rebuildClusterIndex()
      rebuildRows()
    of umClusters:
      clusters = message.clusters
      rebuildClusterIndex()
      rebuildRows()
      maybeStartTitles()
    of umHabits: habitStats = message.habits
    of umStatus: status = message.text
  requestRedraw()

# ---- entry points for the window code -----------------------------------------------------------
proc appInit*() =
  ## Loads the settings and starts the ingest worker (database open and first load overlap with the window setup).
  let settings = loadSettings()
  glassWanted = settings.glass
  glassAlpha = float32(settings.glassAlpha)
  ai = loadAi()
  usageLog = loadUsage()
  storyTitles = loadTitles()
  startWorker()

proc appGlassWanted*(): bool = glassAvailable and glassWanted
  ## The window code asks once after the window exists, and applies it (`gfx.setGlass`) before the first frame.

proc appGlassApplied*(applied: bool) = glassOn = applied

proc appResize*(w, h: float32) =
  ## The window code redraws itself (it knows whether the call comes from inside a draw).
  winW = w
  winH = h

proc appSetDark*(dark: bool) =
  theme = if dark: darkTheme else: lightTheme
  requestRedraw()

proc appRender*() = render()

proc appCursor*(): CursorKind =
  if panelAt(mouseX, mouseY) >= 0: cuHand else: cuArrow

proc appPromptOpen*(): bool =
  ## A text field of the drawn settings window has the focus: the window code feeds typed characters and Ctrl+V to it.
  dialog == dlgSettings and focusField >= 0

proc appMouseMove*(x, y: float32) =
  mouseX = x
  mouseY = y
  updateHot()

proc appMouseLeave*() =
  mouseX = -1; mouseY = -1
  hotK = (-1, -1, -1)
  requestRedraw()

proc appMouseDown*(x, y: float32) =
  mouseX = x
  mouseY = y
  let panelHit = panelAt(mouseX, mouseY)
  if panelHit >= 0:
    let hit = hits[panelHit]
    if hit.kind notin {hkMenu, hkMenuItem}: menuOpen = false
    if hit.kind != hkField: focusField = -1
    if hit.kind notin {hkDropdown, hkModel}: dropOpen = false
    case hit.kind
    of hkRow: selectRow(hit.idx)
    of hkDot:
      if hit.aux != selRow: selectRow(hit.aux)
      if hit.idx < pts.len: selArt = hit.idx
    of hkArticle: openArticle(hit.idx)
    of hkSort: cycleSort()
    of hkMenu: menuOpen = not menuOpen
    of hkMenuItem: pickMenuItem(hit.idx)
    of hkClose, hkCancel: closeDialog()
    of hkOk: applySettings()
    of hkTab: settingsTab = hit.idx
    of hkProvider: chooseProvider(hit.idx)
    of hkModel: chooseModel(hit.idx)
    of hkField: focusField = hit.idx
    of hkFeedOn:
      if hit.idx < feedRows.len: feedRows[hit.idx].enabled = not feedRows[hit.idx].enabled
    of hkFeedDel:
      if hit.idx < feedRows.len: feedRows.delete(hit.idx)
    of hkDaemon: daemonClick(hit.idx)
    of hkFeedAdd:
      addFeed()
      focusField = fNewUrl          # stay in the address field: fix a typo, or add the next one
    of hkReveal: keyShown = not keyShown
    of hkDropdown: dropOpen = not dropOpen
    of hkTest: startTest()
    requestRedraw()
  elif dialog != dlgNone:
    if not inRect(dialogRect(), mouseX, mouseY): closeDialog()    # click on the backdrop = cancel
    requestRedraw()
  elif menuOpen:
    menuOpen = false
    requestRedraw()

proc appRightUp*() =
  ## Right click: bookmark the article under the mouse.
  let panelHit = panelAt(mouseX, mouseY)
  if panelHit < 0: return
  let hit = hits[panelHit]
  var pointIndex = -1
  case hit.kind
  of hkArticle, hkDot: pointIndex = hit.idx
  of hkRow:
    if hit.idx < rows.len and rows[hit.idx].ci < 0: pointIndex = int(rows[hit.idx].members[0])
  of hkSort, hkMenu, hkMenuItem, hkClose, hkOk, hkCancel, hkTab, hkProvider, hkModel, hkField, hkReveal, hkDropdown, hkTest, hkFeedOn, hkFeedDel, hkFeedAdd, hkDaemon: discard
  if pointIndex >= 0:
    toggleBookmark(pointIndex)
    requestRedraw()

proc appWheel*(notches: float32, ctrl: bool) =
  ## notches > 0: wheel up (content moves down). The pane under the mouse scrolls.
  if dialog == dlgDebug:
    debugScroll = clamp(debugScroll - notches * 52, 0'f32, debugMax)
    requestRedraw()
    return
  if dialog == dlgSettings and settingsTab == 0 and not dropOpen:
    feedScroll = clamp(feedScroll - notches * 68, 0'f32, feedMax)
    requestRedraw()
    return
  if dialog == dlgSettings and dropOpen:
    dropScroll = max(0, dropScroll - int(notches))   # clamped when drawn
    requestRedraw()
    return
  if ctrl:
    stepGlass(if notches > 0: 1 else: -1)
    return
  if panelCaptures(mouseX, mouseY): return
  if mouseX <= listRect().right + 8:
    listScroll = clamp(listScroll - notches * wheelStep, 0'f32, listMaxScroll())
  else:
    detailScroll = clamp(detailScroll - notches * wheelStep, 0'f32, detailMax)
  updateHot()
  requestRedraw()

proc appChar*(codepoint: int) =
  ## A typed character for the focused field of the drawn settings window.
  if dialog == dlgSettings and focusField >= 0 and codepoint >= 32 and codepoint != 127:
    typeText($Rune(codepoint))
    requestRedraw()

proc appPaste*(clip: string) =
  if dialog == dlgSettings and focusField >= 0:
    pasteText(clip)
    requestRedraw()

proc appKey*(k: Key) =
  if k == kBackspace:
    if dialog == dlgSettings and focusField >= 0:
      backspaceField()
      requestRedraw()
    return
  if dialog == dlgSettings and k == kEnter:
    if focusField == fNewUrl: addFeed() else: applySettings()
    requestRedraw()
    return
  if dialog != dlgNone and k != kEscape: return
  case k
  of kEscape:
    if dropOpen: dropOpen = false
    elif focusField >= 0: focusField = -1
    elif dialog != dlgNone: closeDialog()
    elif menuOpen: menuOpen = false
    else: habitsOpen = false
  of kUp: moveSelection(-1)
  of kDown: moveSelection(1)
  of kPageUp: moveSelection(-8)
  of kPageDown: moveSelection(8)
  of kHome:
    if rows.len > 0:
      selectRow(0); ensureVisible(0)
  of kEnd:
    if rows.len > 0:
      selectRow(rows.high); ensureVisible(rows.high)
  of kEnter:
    if selArt >= 0: openArticle(selArt)
    elif selRow >= 0 and selRow < rows.len and rows[selRow].ci < 0: openArticle(int(rows[selRow].members[0]))
  of kS: cycleSort()
  of kG:                                # glass on / off
    if glassAvailable:
      glassWanted = not glassWanted
      applyGlass()
      saveGlassSoon()
  of kH: habitsOpen = not habitsOpen    # reading-habit drawer
  of kF5: sendCmd(Cmd(kind: ckRefresh))
  of kNone, kBackspace: discard
  requestRedraw()

proc appUiMsg*(event: UiEvent) =
  case event
  of ueNewData: drainWorker()
  of ueTitles: onTitlesReady()
  of ueModels: testFinished()
  of ueFeedCheck:
    if nativeOnFeedCheck != nil: nativeOnFeedCheck(finishFeedCheck()) else: feedCheckFinished()
  of ueDaemonTest:
    if nativeOnDaemonTest != nil: nativeOnDaemonTest(finishDaemonTest()) else: daemonTestFinished()
  requestRedraw()

proc appTimer*(id: int) =
  if id == TimerSave: saveGlass(glassWanted, userAlpha().float)

proc appShutdown*() = stopWorker()
