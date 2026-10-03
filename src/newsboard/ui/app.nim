## The Newsboard window: frameless Win32 popup composited with Direct2D /
## DirectWrite (gpu.nim, copied from MidashiGawa). Nothing animates, so there is
## no render thread: a frame is drawn on WM_PAINT only (hover, tab change,
## new data, resize all just invalidate the window).
##
## Layout (see layout.nim for the pure parts):
##   tab bar   - category tabs ("Alle", "Energie", ...), drag area, close button
##   hero      - the most important article: source badge, time, title, summary
##   rows      - 5..7 compact lines: source badge, title, time
##   status    - article count / last refresh and AI state (AI off -> raw data)

import std/[times, unicode, strutils, math]
import winim/lean
import winim/shell
import ../model, ../config
import ./gpu, ./layout

const
  WM_FETCHDONE* = WM_APP + 1
  WM_AIDONE*    = WM_APP + 2
  TimerTick     = 1
  TickMs        = 60_000
  MinW = 420'i32
  MinH = 360'i32
  ResizeBorder = 6'i32
  IdRefresh = 1001
  IdTop     = 1002
  IdFeeds   = 1003
  IdSettings = 1004
  IdQuit    = 1005
  IdGear    = 1006
  ClassName = "NewsboardWindow"

type
  Palette = object
    ## All 0xRRGGBB.
    bg, panel, divider, text, muted, accent, onAccent, hot: int

  App* = object
    hwnd*: HWND
    gpu: Gpu
    w, h: int32
    palette: Palette
    themeGen, gpuThemeGen: int
    # fonts (DirectWrite text formats)
    fTab, fTitle, fBody, fSmall, fRow, fBadge, fStatus: ComP
    # data
    board: seq[Headline]
    tabs: seq[string]
    activeTab*: string
    subRows: int
    heroMaxAgeSecs: int
    view: View
    regions: Regions
    tabRects: seq[Box]
    # status line
    lastUpdate*: Time
    aiState*: string      # e.g. "KI aktiv", "KI aus - Rohdaten"
    loaded*: bool
    # input
    hoverTab, hoverRow: int   # -1 = none
    hoverHero, hoverClose, hoverGear, tracking: bool
    alwaysOnTop*: bool
    # callbacks wired by newsboard.nim
    onRefresh*, onToggleTop*, onOpenFeeds*, onOpenSettings*, onGear*, onQuit*, onGeom*, onTick*: proc ()
    onFetchDone*, onAiDone*: proc ()
    onArticleClick*: proc (h: Headline)   # called before the article opens in the browser

var gApp*: App

# ---------------------------------------------------------------- helpers

proc rgbf(c: int): ColorF = color((c shr 16) and 0xFF, (c shr 8) and 0xFF, c and 0xFF)

proc toU16Z(s: string): seq[uint16] =
  let wide = newWideCString(s)
  result = newSeq[uint16](wide.len + 1)
  for i in 0 ..< wide.len: result[i] = cast[uint16](wide[i])

proc systemUsesDark(): bool =
  var v, size: DWORD = 4
  RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
               "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr v, addr size) == 0 and v == 0

proc resolvePalette(): Palette =
  if systemUsesDark():
    Palette(bg: 0x1B1D21, panel: 0x24272D, divider: 0x30343B, text: 0xE8E9EB, muted: 0x8D929B,
            accent: 0x4C8DFF, onAccent: 0xFFFFFF, hot: 0xFF9F43)
  else:
    Palette(bg: 0xF6F5F2, panel: 0xFFFFFF, divider: 0xDEDCD6, text: 0x1E1F22, muted: 0x6B6F76,
            accent: 0x2F6FDE, onAccent: 0xFFFFFF, hot: 0xD9480F)

proc brushColors(p: Palette): array[Brush, ColorF] =
  ## Brush roles are reused (the enum comes from the ticker): brNormal text,
  ## brOld muted text, brAccent accent, brNew text on accent, brHamBg panel,
  ## brHamIcon divider lines, brLoad window background (gear hole), brHighlight "important" colour.
  [brNew: rgbf(p.onAccent), brOld: rgbf(p.muted), brNormal: rgbf(p.text), brAccent: rgbf(p.accent),
   brHamBg: rgbf(p.panel), brHamIcon: rgbf(p.divider), brLoad: rgbf(p.bg), brHighlight: rgbf(p.hot)]

proc measure(fmt: ComP, text: string): float32 =
  var layout = createLayout(fmt, toU16Z(text), 100000, 1000)
  if layout == nil: return 0
  result = metrics(layout).widthIncludingTrailingWhitespace
  release(layout)

proc ellipsize(fmt: ComP, text: string, maxW: float32): string =
  ## Longest prefix (on rune boundaries) that fits maxW with a trailing "…".
  if maxW <= 0: return ""
  if measure(fmt, text) <= maxW: return text
  let runes = text.toRunes()
  var lo = 0
  var hi = runes.len
  while lo < hi:
    let mid = (lo + hi + 1) div 2
    if measure(fmt, $runes[0 ..< mid] & "…") <= maxW: lo = mid else: hi = mid - 1
  if lo == 0: "…" else: $runes[0 ..< lo] & "…"

proc drawText(dc: ComP, fmt: ComP, text: string, r: Box, brush: ComP) =
  if text.len == 0 or r.w <= 0 or r.h <= 0: return
  var layout = createLayout(fmt, toU16Z(text), r.w, r.h)
  if layout == nil: return
  pushClip(dc, r.x, r.y, r.x + r.w, r.y + r.h)
  drawLayout(dc, r.x, r.y, layout, brush)
  popClip(dc)
  release(layout)

proc drawBadge(dc: ComP, a: var App, text: string, x, y: float32, maxW: float32): float32 =
  ## Source badge: accent pill with light text. Returns the badge's width.
  let label = ellipsize(a.fBadge, text, maxW - 14)
  let w = measure(a.fBadge, label) + 14
  fillRect(dc, x, y, x + w, y + 18, a.gpu.brushes[brAccent])
  drawText(dc, a.fBadge, label, Box(x: x + 7, y: y, w: w - 7, h: 18), a.gpu.brushes[brNew])
  w

# ---------------------------------------------------------------- state / layout

proc recompute(a: var App) =
  a.view = selectView(a.board, a.activeTab, a.heroMaxAgeSecs, a.subRows)
  a.regions = computeRegions(a.w.float32, a.h.float32, a.subRows)

proc requestRender*() =
  if gApp.hwnd != 0: discard InvalidateRect(gApp.hwnd, nil, FALSE)

proc setBoard*(board: seq[Headline]) =
  gApp.board = board
  gApp.loaded = true
  recompute(gApp)
  requestRender()

proc setCategories*(categories: seq[string]) =
  gApp.tabs = tabNames(categories)
  if gApp.activeTab notin gApp.tabs: gApp.activeTab = AllTab
  recompute(gApp)
  requestRender()

proc setViewOptions*(subRows, heroMaxAgeHours: int) =
  gApp.subRows = subRows
  gApp.heroMaxAgeSecs = heroMaxAgeHours * 3600
  recompute(gApp)
  requestRender()

proc setStatus*(aiState: string) =
  gApp.aiState = aiState
  requestRender()

proc setAlwaysOnTop*(on: bool) =
  gApp.alwaysOnTop = on
  if gApp.hwnd != 0:
    discard SetWindowPos(gApp.hwnd, if on: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
                         SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc windowRect*(): tuple[x, y, w, h: int] =
  var r: RECT
  if gApp.hwnd == 0 or GetWindowRect(gApp.hwnd, addr r) == 0: return (0, 0, 0, 0)
  (r.left.int, r.top.int, (r.right - r.left).int, (r.bottom - r.top).int)

# ---------------------------------------------------------------- fonts

proc freeFonts(a: var App) =
  for f in [addr a.fTab, addr a.fTitle, addr a.fBody, addr a.fSmall, addr a.fRow, addr a.fBadge, addr a.fStatus]:
    release(f[])

proc buildFonts(a: var App) =
  freeFonts(a)
  const fam = "Segoe UI"
  a.fTab    = createFormat(fam, false, 14, false)
  a.fTitle  = createFormat(fam, true, 21, false, wrap = true)
  a.fBody   = createFormat(fam, false, 14.5, false, wrap = true)
  a.fSmall  = createFormat(fam, false, 12, false)
  a.fRow    = createFormat(fam, false, 14.5, false)
  a.fBadge  = createFormat(fam, true, 11, false)
  a.fStatus = createFormat(fam, false, 11.5, false)

# ---------------------------------------------------------------- drawing

proc drawHero(dc: ComP, a: var App) =
  let r = a.regions.hero
  if a.view.hero < 0:
    let msg = if not a.loaded: "Lade Feeds…" else: "Keine Meldungen in dieser Kategorie."
    drawText(dc, a.fTab, msg, Box(x: r.x, y: r.y, w: r.w, h: 40), a.gpu.brushes[brOld])
    return
  let h = a.board[a.view.hero]
  fillRect(dc, r.x, r.y, r.x + r.w, r.y + r.h, a.gpu.brushes[brHamBg])
  if a.hoverHero:
    fillRect(dc, r.x, r.y, r.x + 3, r.y + r.h, a.gpu.brushes[brAccent])
  let ix = r.x + 16
  let iw = r.w - 32
  var y = r.y + 14
  let badgeW = drawBadge(dc, a, h.feedTitle, ix, y, iw * 0.5)
  var meta = relativeTime(h.displayTime(), getTime())
  if h.category.len > 0: meta = h.category & (if meta.len > 0: "  ·  " & meta else: "")
  drawText(dc, a.fSmall, meta, Box(x: ix + badgeW + 10, y: y, w: iw - badgeW - 10 - 110, h: 18),
           a.gpu.brushes[brOld])
  if h.aiDone:
    drawText(dc, a.fSmall, "Wichtigkeit " & $h.score & "/10",
             Box(x: ix + iw - 110, y: y, w: 110, h: 18),
             if h.score >= 8: a.gpu.brushes[brHighlight] else: a.gpu.brushes[brOld])
  y += 28
  let title = clipTitle(h.title, 150)
  var titleH = 58'f32
  var measured = createLayout(a.fTitle, toU16Z(title), iw, 1000)
  if measured != nil:
    titleH = min(metrics(measured).height, 58'f32)
    release(measured)
  drawText(dc, a.fTitle, title, Box(x: ix, y: y, w: iw, h: 58), a.gpu.brushes[brNormal])
  y += titleH + 8
  let summary = if h.aiSummary.len > 0: h.aiSummary else: h.summary
  drawText(dc, a.fBody, clipTitle(summary, 260), Box(x: ix, y: y, w: iw, h: r.y + r.h - y - 8),
           a.gpu.brushes[brOld])

proc drawRows(dc: ComP, a: var App) =
  let now = getTime()
  for i, idx in a.view.rows:
    let r = a.regions.rows[i]
    let h = a.board[idx]
    if i == a.hoverRow:
      fillRect(dc, r.x, r.y, r.x + r.w, r.y + r.h - 1, a.gpu.brushes[brHamBg])
    fillRect(dc, r.x, r.y + r.h - 1, r.x + r.w, r.y + r.h, a.gpu.brushes[brHamIcon])
    let cy = r.y + (r.h - 18) / 2
    let timeW = 78'f32
    let badgeW = drawBadge(dc, a, h.feedTitle, r.x + 8, cy, 120)
    let tx = r.x + 8 + badgeW + 12
    let tw = r.x + r.w - timeW - 8 - tx
    let titleBrush = if h.aiDone and h.score >= 8: a.gpu.brushes[brHighlight] else: a.gpu.brushes[brNormal]
    drawText(dc, a.fRow, ellipsize(a.fRow, h.title, tw), Box(x: tx, y: r.y, w: tw, h: r.h), titleBrush)
    drawText(dc, a.fSmall, relativeTime(h.displayTime(), now),
             Box(x: r.x + r.w - timeW - 4, y: r.y, w: timeW, h: r.h), a.gpu.brushes[brOld])

proc drawTabs(dc: ComP, a: var App) =
  let bar = a.regions.tabBar
  fillRect(dc, bar.x, bar.y + bar.h - 1, bar.x + bar.w, bar.y + bar.h, a.gpu.brushes[brHamIcon])
  a.tabRects.setLen(0)
  var x = Pad
  for i, name in a.tabs:
    let w = measure(a.fTab, name) + 26
    let r = Box(x: x, y: 0, w: w, h: bar.h)
    a.tabRects.add(r)
    let active = name == a.activeTab
    if i == a.hoverTab and not active:
      fillRect(dc, r.x, 6, r.x + r.w, bar.h - 6, a.gpu.brushes[brHamBg])
    drawText(dc, a.fTab, name, Box(x: r.x + 13, y: 0, w: w - 13, h: bar.h),
             if active: a.gpu.brushes[brNormal] else: a.gpu.brushes[brOld])
    if active:
      fillRect(dc, r.x + 8, bar.h - 3, r.x + r.w - 8, bar.h - 1, a.gpu.brushes[brAccent])
    x += w + 2
  # gear icon: ring + 8 teeth + hole, from ellipses (only axis-aligned primitives exist)
  let g = a.regions.gearBtn
  if a.hoverGear: fillRect(dc, g.x, g.y, g.x + g.w, g.y + g.h - 1, a.gpu.brushes[brHamBg])
  let gx = g.x + g.w / 2
  let gy = (g.h - 1) / 2
  let gb = if a.hoverGear: a.gpu.brushes[brNormal] else: a.gpu.brushes[brOld]
  for k in 0 ..< 8:
    let ang = k.float * PI / 4
    fillEllipse(dc, gx + cos(ang).float32 * 8, gy + sin(ang).float32 * 8, 2.4, 2.4, gb)
  fillEllipse(dc, gx, gy, 7, 7, gb)
  fillEllipse(dc, gx, gy, 3, 3, a.gpu.brushes[brLoad])
  # close button
  let c = a.regions.closeBtn
  if a.hoverClose: fillRect(dc, c.x, c.y, c.x + c.w, c.y + c.h - 1, a.gpu.brushes[brHamBg])
  let cx = c.x + c.w / 2
  let cy = (c.h - 1) / 2
  # a drawn "x" would need lines; two thin squares are enough at this size
  for d in -5 .. 5:
    fillRect(dc, cx + d.float32 - 0.5, cy + d.float32 - 0.5, cx + d.float32 + 0.5, cy + d.float32 + 0.5,
             a.gpu.brushes[brOld])
    fillRect(dc, cx + d.float32 - 0.5, cy - d.float32 - 0.5, cx + d.float32 + 0.5, cy - d.float32 + 0.5,
             a.gpu.brushes[brOld])

proc drawStatus(dc: ComP, a: var App) =
  let s = a.regions.status
  var left = $a.board.len & " Meldungen"
  if a.lastUpdate.toUnix() > 0: left.add("  ·  aktualisiert " & a.lastUpdate.local().format("HH:mm"))
  drawText(dc, a.fStatus, left, Box(x: Pad, y: s.y, w: s.w * 0.55, h: s.h), a.gpu.brushes[brOld])
  let ai = a.aiState
  drawText(dc, a.fStatus, ai, Box(x: s.w * 0.55, y: s.y, w: s.w * 0.45 - Pad, h: s.h),
           a.gpu.brushes[brOld])

proc drawFrame(a: var App) =
  let dc = a.gpu.deviceContext
  clear(dc, rgbf(a.palette.bg))
  drawTabs(dc, a)
  drawHero(dc, a)
  drawRows(dc, a)
  drawStatus(dc, a)
  # hairline window border
  let b = a.gpu.brushes[brHamIcon]
  let W = a.w.float32
  let H = a.h.float32
  fillRect(dc, 0, 0, W, 1, b); fillRect(dc, 0, H - 1, W, H, b)
  fillRect(dc, 0, 0, 1, H, b); fillRect(dc, W - 1, 0, W, H, b)

proc paint(a: var App) =
  if a.hwnd == 0 or a.w <= 0 or a.h <= 0: return
  if a.gpu.deviceContext == nil:
    if not initGpu(a.gpu, a.hwnd, a.w, a.h, brushColors(a.palette)):
      return
    a.gpuThemeGen = a.themeGen
    buildFonts(a)
  if not resizeGpu(a.gpu, a.w, a.h):
    releaseGpu(a.gpu); freeFonts(a); requestRender(); return
  if a.gpuThemeGen != a.themeGen:
    if setBrushColors(a.gpu, brushColors(a.palette)): a.gpuThemeGen = a.themeGen
  a.gpu.beginFrame()
  drawFrame(a)
  let hr = a.gpu.endDrawFrame()
  if hr < 0:
    # device lost / target must be rebuilt: drop everything, next paint re-inits
    releaseGpu(a.gpu); freeFonts(a); requestRender(); return
  discard a.gpu.presentFrame()

# ---------------------------------------------------------------- input

proc openUrl(url: string) =
  if url.len > 0:
    discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

proc xOf(lp: LPARAM): float32 = int16(lp and 0xFFFF).float32
proc yOf(lp: LPARAM): float32 = int16((lp shr 16) and 0xFFFF).float32

proc hitTest(a: App, x, y: float32): tuple[tab, row: int, hero, close, gear: bool] =
  result = (-1, -1, false, false, false)
  if a.regions.gearBtn.contains(x, y): result.gear = true; return
  if a.regions.closeBtn.contains(x, y): result.close = true; return
  if y < TabBarH:
    for i, r in a.tabRects:
      if r.contains(x, y): result.tab = i; return
    return
  if a.view.hero >= 0 and a.regions.hero.contains(x, y): result.hero = true; return
  let row = rowAt(a.regions, x, y)
  if row >= 0 and row < a.view.rows.len: result.row = row

proc updateHover(a: var App, x, y: float32) =
  let hit = hitTest(a, x, y)
  if hit.tab != a.hoverTab or hit.row != a.hoverRow or hit.hero != a.hoverHero or hit.close != a.hoverClose or
     hit.gear != a.hoverGear:
    a.hoverTab = hit.tab; a.hoverRow = hit.row; a.hoverHero = hit.hero; a.hoverClose = hit.close
    a.hoverGear = hit.gear
    requestRender()

proc showMenu(a: var App, x, y: int32) =
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, IdRefresh, "Jetzt aktualisieren")
  discard AppendMenuW(menu, UINT(MF_STRING or (if a.alwaysOnTop: MF_CHECKED else: 0)), IdTop, "Immer im Vordergrund")
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, IdGear, "Einstellungen…")
  discard AppendMenuW(menu, MF_STRING, IdFeeds, "feeds.json öffnen")
  discard AppendMenuW(menu, MF_STRING, IdSettings, "settings.json öffnen")
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, IdQuit, "Beenden")
  discard SetForegroundWindow(a.hwnd)
  let cmd = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, x, y, 0, a.hwnd, nil)
  discard DestroyMenu(menu)
  template call(cb: proc ()) =
    if not cb.isNil: cb()
  case cmd.int
  of IdRefresh: call(a.onRefresh)
  of IdTop: call(a.onToggleTop)
  of IdGear: call(a.onGear)
  of IdFeeds: call(a.onOpenFeeds)
  of IdSettings: call(a.onOpenSettings)
  of IdQuit: call(a.onQuit)
  else: discard

proc dwmSetWindowAttribute(hwnd: HWND, attr: DWORD, value: pointer, size: DWORD): int32
  {.stdcall, dynlib: "dwmapi.dll", importc: "DwmSetWindowAttribute".}

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    gApp.hwnd = hwnd
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    gApp.w = rc.right; gApp.h = rc.bottom
    discard SetTimer(hwnd, TimerTick, UINT(TickMs), nil)
    var pref: int32 = 2 # DWMWCP_ROUND (Windows 11); harmless error elsewhere
    discard dwmSetWindowAttribute(hwnd, 33, addr pref, 4)
    result = 0
  of WM_SIZE:
    gApp.w = LOWORD(lParam).int32; gApp.h = HIWORD(lParam).int32
    recompute(gApp)
    requestRender()
    result = 0
  of WM_GETMINMAXINFO:
    let mmi = cast[ptr MINMAXINFO](lParam)
    mmi.ptMinTrackSize = POINT(x: MinW, y: MinH)
    result = 0
  of WM_PAINT:
    discard ValidateRect(hwnd, nil)
    paint(gApp)
    result = 0
  of WM_ERASEBKGND:
    result = 1
  of WM_NCHITTEST:
    var p = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
    discard ScreenToClient(hwnd, addr p)
    let x = p.x; let y = p.y
    let left = x < ResizeBorder; let right = x >= gApp.w - ResizeBorder
    let top = y < ResizeBorder; let bottom = y >= gApp.h - ResizeBorder
    if top and left: result = HTTOPLEFT
    elif top and right: result = HTTOPRIGHT
    elif bottom and left: result = HTBOTTOMLEFT
    elif bottom and right: result = HTBOTTOMRIGHT
    elif left: result = HTLEFT
    elif right: result = HTRIGHT
    elif top: result = HTTOP
    elif bottom: result = HTBOTTOM
    else:
      let hit = hitTest(gApp, x.float32, y.float32)
      # empty tab-bar space and the status bar drag the window
      if (y.float32 < TabBarH and hit.tab < 0 and not hit.close and not hit.gear) or y.float32 >= gApp.regions.status.y:
        result = HTCAPTION
      else:
        result = HTCLIENT
  of WM_MOUSEMOVE:
    if not gApp.tracking:
      var te = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: hwnd)
      discard TrackMouseEvent(addr te)
      gApp.tracking = true
    updateHover(gApp, xOf(lParam), yOf(lParam))
    result = 0
  of WM_MOUSELEAVE:
    gApp.tracking = false
    updateHover(gApp, -1, -1)
    result = 0
  of WM_SETCURSOR:
    if LOWORD(lParam).int == HTCLIENT:
      let hot = gApp.hoverTab >= 0 or gApp.hoverRow >= 0 or gApp.hoverHero or gApp.hoverClose or gApp.hoverGear
      discard SetCursor(LoadCursorW(HINSTANCE(0), if hot: IDC_HAND else: IDC_ARROW))
      result = 1
    else:
      result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_LBUTTONUP:
    let hit = hitTest(gApp, xOf(lParam), yOf(lParam))
    if hit.gear:
      if not gApp.onGear.isNil: gApp.onGear()
    elif hit.close:
      if not gApp.onQuit.isNil: gApp.onQuit()
    elif hit.tab >= 0 and hit.tab < gApp.tabs.len:
      gApp.activeTab = gApp.tabs[hit.tab]
      recompute(gApp)
      requestRender()
    elif hit.hero and gApp.view.hero >= 0:
      if not gApp.onArticleClick.isNil: gApp.onArticleClick(gApp.board[gApp.view.hero])
      openUrl(gApp.board[gApp.view.hero].link)
    elif hit.row >= 0:
      if not gApp.onArticleClick.isNil: gApp.onArticleClick(gApp.board[gApp.view.rows[hit.row]])
      openUrl(gApp.board[gApp.view.rows[hit.row]].link)
    result = 0
  of WM_CONTEXTMENU:
    var x = GET_X_LPARAM(lParam)
    var y = GET_Y_LPARAM(lParam)
    if x == -1 and y == -1:
      let wr = windowRect(); x = wr.x; y = wr.y
    showMenu(gApp, x.int32, y.int32)
    result = 0
  of WM_EXITSIZEMOVE:
    if not gApp.onGeom.isNil: gApp.onGeom()
    result = 0
  of WM_TIMER:
    if wParam.int == TimerTick:
      if not gApp.onTick.isNil: gApp.onTick()
      requestRender() # relative timestamps age
    result = 0
  of WM_SETTINGCHANGE:
    let p = resolvePalette()
    if p != gApp.palette:
      gApp.palette = p
      inc gApp.themeGen
      requestRender()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_FETCHDONE:
    if not gApp.onFetchDone.isNil: gApp.onFetchDone()
    result = 0
  of WM_AIDONE:
    if not gApp.onAiDone.isNil: gApp.onAiDone()
    result = 0
  of WM_CLOSE:
    if not gApp.onQuit.isNil: gApp.onQuit() else: discard DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    discard KillTimer(hwnd, TimerTick)
    releaseGpu(gApp.gpu)
    freeFonts(gApp)
    PostQuitMessage(0)
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc createMainWindow*(x, y, w, h: int32, onTop: bool): HWND =
  gApp.palette = resolvePalette()
  gApp.hoverTab = -1; gApp.hoverRow = -1
  gApp.activeTab = AllTab
  gApp.tabs = @[AllTab]
  gApp.subRows = 6
  gApp.heroMaxAgeSecs = 24 * 3600
  gApp.alwaysOnTop = onTop
  gApp.w = w; gApp.h = h

  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hIcon = LoadIconW(0, IDI_APPLICATION)
  let cn = +$ClassName
  wc.lpszClassName = cn
  discard RegisterClassExW(addr wc)

  var ex = DWORD(WS_EX_NOREDIRECTIONBITMAP or WS_EX_APPWINDOW)
  if onTop: ex = ex or DWORD(WS_EX_TOPMOST)
  result = CreateWindowExW(ex, ClassName, "Newsboard",
                           DWORD(WS_POPUP or WS_VISIBLE or WS_MINIMIZEBOX or WS_SYSMENU),
                           x, y, w, h, 0, 0, GetModuleHandleW(nil), nil)
