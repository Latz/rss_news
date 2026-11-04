## GlanceNews - ambient single-headline RSS widget.
## Rendering: shared `wingpu` layer (Direct3D 11 + Direct2D + DirectWrite + DirectComposition),
## frosted glass via DWM blur-behind (Windows 10) / system backdrop (Windows 11 22H2+).
import std/[strutils, locks, os]
from std/times import getTime, toUnix
import winim/lean
import winim/inc/dwmapi
import winim/inc/uxtheme
import winim/inc/shellapi
import wingpu
import feedlink, feedbackend
import types, anim, selection, feeds, config, wstr, daemonfeed, theme, layout, settings, settingsdlg, impressions

const
  WM_FETCHED = WM_APP + 1
  WM_FEEDLINK = WM_APP + 2
  TIMER_ANIM = 1
  TIMER_ROTATE = 2
  TIMER_RESUME = 3
  TIMER_REFRESH = 4
  TIMER_THEME = 5
  WinW = float32(layout.WinW)   # the geometry is shared with Linux (layout.nim), here as float32
  H0 = float32(layout.H0)
  H1 = float32(layout.H1)
  Radius = 8'f32
  IDM_PIN = 101
  IDM_NEXT = 102
  IDM_REFRESH = 103
  IDM_OPEN = 104
  IDM_QUIT = 105
  IDM_SETTINGS = 106

type
  Brush = enum
    brInk,       ## dynamic: text colour, alpha changes per frame (morph / fade)
    brAccent,    ## dynamic: priority bar, button
    brGlass,     ## pill / card fill
    brRim,       ## 1px rim of window and cards
    brSpecular   ## light edge along the top

var
  hwnd: HWND
  cfg = DefaultSettings            ## settings of glancenews.conf
  pal = DarkPalette                ## colours of the theme in use (see applyTheme)
  seen: SeenStore                  ## shown headlines, kept across restarts (glancenews.seen)
  seenDirty = false
  st = WidgetState(isPinnedTop: true, rotationIntervalSec: 30, currentIndex: -1)
  scale = 1'f32
  win11Backdrop = false
  gpu: Gpu
  fHeadline, fMeta, fSummary, fPill, fButton: ComP
  prevItem, curItem: HeadlineItem
  morphStart: uint64
  morphing = false
  expandP = 0'f32
  expandDir = 0
  lastTick: uint64
  animOn = false
  trackingLeave = false
  dragging = false
  dragMoved = false
  dragCursor, dragWin: POINT
  baseY = 0'i32                    ## top edge of the collapsed widget
  flipUp = false                   ## near the bottom of the work area the widget expands upwards
  btnHot = false
  feedList: seq[FeedSource]
  fetching = false
  own: OwnFetch              # own fetching: feedcore fetcher state (feedstate.json next to the exe)
  daemonRowid = 0'i64
  daemonItems: seq[HeadlineItem]   ## everything read from feeds.db so far (merged and aged by mergeClusters)
  feedStatus = ""                  ## which way fetches, from the feedlink thread

proc nowUnix(): int64 = getTime().toUnix
proc tick(): uint64 = uint64(GetTickCount64())

proc `[]`(brushes: seq[ComP], role: Brush): ComP = brushes[ord role]

# ------------------------------------------------------------------ helpers

proc workArea(): RECT =
  discard SystemParametersInfo(SPI_GETWORKAREA, 0, addr result, 0)

proc placeholder(): HeadlineItem =
  HeadlineItem(title: (if fetching: "Lade Nachrichten …" else: "Keine Nachrichten (feeds.txt prüfen)"),
               publisher: "GlanceNews", pubTime: 0, priority: plLow, publishers: @["GlanceNews"])

proc ageText(timestamp: int64): string =
  if timestamp <= 0: return ""
  let minutes = (nowUnix() - timestamp) div 60
  if minutes < 1: " • gerade eben"
  elif minutes < 60: " • vor " & $minutes & "m"
  elif minutes < 48 * 60: " • vor " & $(minutes div 60) & "h"
  else: " • vor " & $(minutes div 1440) & "d"

proc metaOf(item: HeadlineItem): string = item.publisher & ageText(item.pubTime)

proc col(red, green, blue, alpha: float32): ColorF = ColorF(r: red, g: green, b: blue, a: alpha)

proc pc(color: Color, alpha = 1.0): ColorF =
  ## A palette colour with an extra alpha factor.
  ColorF(r: color.r.float32, g: color.g.float32, b: color.b.float32, a: float32(color.a * alpha))

proc accentColor(priority: PriorityLevel): ColorF =
  case priority
  of plBreaking: col(1.0, 0.40, 0.15, 1)
  of plHigh: col(0.25, 0.55, 1.0, 1)
  else: col(0.60, 0.60, 0.64, 1)

proc heightDip(): float32 = float32(heightAt(expandP.float))

proc popOff(): float32 = float32(popoverOffset(flipUp))   ## flipped: the popover sits above the header

proc btnRect(): RectF =
  let box = buttonBox(flipUp)
  RectF(left: float32(box.left), top: float32(box.top), right: float32(box.right), bottom: float32(box.bottom))

proc openUrl(url: string) =
  if not (url.startsWith("http://") or url.startsWith("https://")): return
  var w = toWz(url)
  var operation = toWz("open")
  discard ShellExecuteW(0, wp(operation), wp(w), nil, nil, SW_SHOWNORMAL)

proc saveWindowState() =
  var rect: RECT
  GetWindowRect(hwnd, addr rect)
  saveState(SavedState(x: rect.left, y: baseY, pinned: st.isPinnedTop, valid: true))

# ------------------------------------------------------------------ rendering

proc setColor(brush: ComP, color: ColorF) =
  ## ID2D1SolidColorBrush::SetColor (slot 8)
  var colorCopy = color
  slot(brush, 8, proc(self: ComP, color: ptr ColorF) {.stdcall.})(brush, addr colorCopy)

proc setEllipsis(layout: ComP) =
  ## Trailing "…" when the text overflows its box (IDWriteTextFormat::SetTrimming, slot 9;
  ## IDWriteFactory::CreateEllipsisTrimmingSign, slot 20). A layout is-a text format.
  let factory = dwriteFactory()
  var sign: ComP
  if slot(factory, 20, proc(self: ComP, fmt: ComP, output: ptr ComP): Hr {.stdcall.})(factory, layout, addr sign) >= 0:
    var trimming: array[3, uint32] = [1'u32, 0, 0]   # DWRITE_TRIMMING_GRANULARITY_CHARACTER
    discard slot(layout, 9, proc(self: ComP, trimming: ptr array[3, uint32], sign: ComP): Hr {.stdcall.})(
      layout, addr trimming, sign)
    release(sign)

proc drawText(text: string, fmt: ComP, x, y, w, h: float32, brush: ComP) =
  if text.len == 0: return
  var layout = createLayout(fmt, toWz(text), w, h)
  if layout == nil: return
  setEllipsis(layout)
  drawLayout(gpu.deviceContext, x, y, layout, brush)
  release(layout)

proc textWidth(text: string, fmt: ComP): float32 =
  var layout = createLayout(fmt, toWz(text), 400, 24)
  if layout == nil: return float32(text.len) * 6
  result = metrics(layout).widthIncludingTrailingWhitespace
  release(layout)

proc brushColors(): seq[ColorF] =
  @[col(1, 1, 1, 1), col(0.25, 0.55, 1, 1), col(1, 1, 1, 0.09), col(1, 1, 1, 0.14), col(1, 1, 1, 0.22)]

proc ensureGpu(): bool =
  if gpu.deviceContext != nil: return true
  var rect: RECT
  GetClientRect(hwnd, addr rect)
  if not initGpu(gpu, hwnd, max(1, rect.right), max(1, rect.bottom), brushColors()): return false
  let ctx = gpu.deviceContext
  # ID2D1RenderTarget::SetDpi (slot 51): draw in DIPs, the swapchain is in device pixels
  slot(ctx, 51, proc(self: ComP, dx, dy: float32) {.stdcall.})(ctx, 96'f32 * scale, 96'f32 * scale)
  true

proc drawHeader(item: HeadlineItem, dy, alpha: float32) =
  if alpha <= 0.001: return
  let ink = gpu.brushes[brInk]
  setColor(ink, pc(pal.ink, alpha))
  drawText(item.title, fHeadline, 16, 7 + dy, WinW - 28, 40, ink)   # two lines
  setColor(ink, pc(pal.meta, alpha))
  drawText(metaOf(item), fMeta, 16, 49 + dy, WinW - 28, 16, ink)

proc draw() =
  if not ensureGpu(): return
  let ctx = gpu.deviceContext
  let h = heightDip()
  let ink = gpu.brushes[brInk]
  let accent = gpu.brushes[brAccent]
  gpu.beginFrame()
  # translucent tint: the DWM blurs the desktop behind every non-opaque pixel
  setColor(gpu.brushes[brGlass], pc(pal.glass))
  setColor(gpu.brushes[brRim], pc(pal.rim))
  setColor(gpu.brushes[brSpecular], pc(pal.specular))
  clear(ctx, col(pal.tint.r.float32, pal.tint.g.float32, pal.tint.b.float32, if win11Backdrop: 0.28 else: 0.55))
  strokeRoundedRect(ctx, 0.5, 0.5, WinW - 0.5, h - 0.5, Radius, gpu.brushes[brRim])
  fillRect(ctx, Radius, 1, WinW - Radius, 2, gpu.brushes[brSpecular])

  let shown = if st.currentIndex in 0 ..< st.headlines.len: curItem else: placeholder()
  setColor(accent, accentColor(shown.priority))
  fillRect(ctx, 0, 10, 3, h - 10, accent)

  # header with morph
  let headerY = float32(headerOffset(flipUp, h.float))   # header offset: at the bottom edge when flipped
  pushClip(ctx, 4, headerY, WinW, headerY + H0)
  if morphing:
    let progress = clamp01(float32(tick() - morphStart) / float32(MorphMs))
    let eased = easeOutCubic(progress)
    drawHeader(prevItem, headerY - SlidePx * eased, 1 - eased)
    drawHeader(shown, headerY + SlidePx * (1 - eased), eased)
  else:
    drawHeader(shown, headerY, 1)
  popClip(ctx)

  # popover content
  if expandP > 0.02:
    let alpha = clamp01((expandP - 0.1) / 0.9)
    let offset = popOff()
    pushClip(ctx, 4, H0 - 2 + offset, WinW, h + offset)
    # summary card
    fillRoundedRect(ctx, 10, 66 + offset, WinW - 10, 118 + offset, 10, gpu.brushes[brGlass])
    strokeRoundedRect(ctx, 10.5, 66.5 + offset, WinW - 10.5, 117.5 + offset, 10, gpu.brushes[brRim])
    setColor(ink, pc(pal.summary, alpha))
    drawText(shown.summary, fSummary, 18, 71 + offset, WinW - 36, 44, ink)
    var x = 16'f32
    let b = btnRect()
    for i, publisher in shown.publishers:
      if i >= 3: break
      let w = textWidth(publisher, fPill) + 18
      if x + w > b.left - 6: break
      fillRoundedRect(ctx, x, 124 + offset, x + w, 144 + offset, 10, gpu.brushes[brGlass])
      strokeRoundedRect(ctx, x + 0.5, 124.5 + offset, x + w - 0.5, 143.5 + offset, 10, gpu.brushes[brRim])
      setColor(ink, pc(pal.pillText, alpha))
      drawText(publisher, fPill, x, 124 + offset, w, 20, ink)
      x += w + 6
    let accentValue = accentColor(plHigh)
    setColor(accent, col(accentValue.r, accentValue.g, accentValue.b, alpha * (if btnHot: 1.0 else: 0.82)))
    fillRoundedRect(ctx, b.left, b.top, b.right, b.bottom, 12, accent)
    setColor(ink, col(1, 1, 1, alpha))
    drawText("Read More", fButton, b.left, b.top, b.right - b.left, b.bottom - b.top, ink)
    popClip(ctx)

  if gpu.endDrawFrame() < 0:
    releaseGpu(gpu)          # device lost / target invalid: rebuilt on the next draw
  else:
    discard gpu.presentFrame()

proc applyLayout() =
  let hpx = int32(heightDip() * scale + 0.5)
  let wpx = int32(WinW * scale + 0.5)
  var rect: RECT
  GetWindowRect(hwnd, addr rect)
  let area = workArea()
  let h0px = int32(H0 * scale + 0.5)
  let fullPx = int32(H1 * scale + 0.5)
  # expanded, the widget would leave the work area at the bottom: grow upwards (header stays put) if there is room
  flipUp = flipsUp(baseY, fullPx, h0px, area.top, area.bottom)
  let y = int32(windowTop(baseY, hpx, h0px, flipUp, area.top, area.bottom))
  if rect.bottom - rect.top != hpx or rect.top != y:
    SetWindowPos(hwnd, 0, rect.left, y, wpx, hpx, SWP_NOZORDER or SWP_NOACTIVATE)
    if not win11Backdrop:
      # Windows 10 has no DWM corner preference: clip window and blur to a rounded region.
      SetWindowRgn(hwnd, CreateRoundRectRgn(0, 0, wpx + 1, hpx + 1, int32(Radius * 2 * scale), int32(Radius * 2 * scale)), TRUE)

proc ensureAnim() =
  applyLayout()   # also decides whether the widget expands upwards
  draw()
  if not animOn:
    animOn = true
    lastTick = tick()
    SetTimer(hwnd, TIMER_ANIM, 16, nil)

proc onAnimTick() =
  let now = tick()
  let deltaMs = float32(now - lastTick)
  lastTick = now
  var active = false
  if morphing:
    if now - morphStart >= MorphMs.uint64: morphing = false else: active = true
  if expandDir != 0:
    expandP = clamp01(expandP + float32(expandDir) * deltaMs / float32(ExpandMs))
    if (expandDir > 0 and expandP >= 1) or (expandDir < 0 and expandP <= 0): expandDir = 0
    else: active = true
  applyLayout()
  draw()
  if not active:
    KillTimer(hwnd, TIMER_ANIM)
    animOn = false

# ------------------------------------------------------------------ headline logic

proc showIndex(idx: int, animate: bool) =
  if idx < 0 or idx >= st.headlines.len: return
  prevItem = if st.currentIndex in 0 ..< st.headlines.len: curItem else: placeholder()
  st.currentIndex = idx
  inc st.headlines[idx].impressionCount
  st.headlines[idx].lastShownTimestamp = nowUnix()
  curItem = st.headlines[idx]
  seen.remember(curItem)
  seenDirty = true
  morphing = animate
  morphStart = tick()
  ensureAnim()

proc nextHeadline() =
  if st.headlines.len == 0: return
  let n = pickNext(st.headlines, st.currentIndex, nowUnix())
  if n != st.currentIndex or st.headlines.len == 1: showIndex(n, n != st.currentIndex)

proc startRotation() =
  SetTimer(hwnd, TIMER_ROTATE, UINT(st.rotationIntervalSec * 1000), nil)

proc notifyFetched(context: int) {.nimcall, gcsafe.} =
  ## Runs on the fetch thread: only wakes the UI thread.
  discard PostMessage(cast[HWND](context), WM_FETCHED, 0, 0)

proc startFetch(manual = false) =
  ## `manual`: refresh now, whatever the per-feed schedule says.
  if fetching: return
  fetching = startOwnFetch(own, feedList, 10, manual, notifyFetched, int(hwnd))

proc applyItems(fresh: seq[HeadlineItem]) =
  ## Replaces the shown set (keeping impression counts and the current headline where it survives).
  var fresh = fresh
  if fresh.len > 0:
    let curId = if st.currentIndex in 0 ..< st.headlines.len: st.headlines[st.currentIndex].id else: ""
    for item in fresh.mitems: seen.recall(item)
    st.headlines = fresh
    st.currentIndex = -1
    for i, item in st.headlines:
      if item.id == curId: st.currentIndex = i
    if st.currentIndex < 0:
      showIndex(pickNext(st.headlines, -1, nowUnix()), true)
    else:
      curItem = st.headlines[st.currentIndex]
      draw()
  else:
    draw()
  discard SetProcessWorkingSetSize(GetCurrentProcess(), cast[SIZE_T](-1), cast[SIZE_T](-1))

proc applyFetched() =
  let (ready, fresh) = collectOwnFetch(own, feedList, nowUnix())
  if not ready: return
  fetching = false
  applyItems(fresh)

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new articles from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    if event.feedsChanged and adoptDaemonFeeds(feedList, event.feeds): saveFeeds(feedList, feedDaemonNever())
    if event.modeChanged and event.mode == fmBuiltin: startFetch(true)   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if event.newData or (event.modeChanged and event.mode == fmDaemon):
      let (items, last) = readDaemonItems(daemonRowid, nowUnix(), feedList)
      daemonRowid = last
      daemonItems.add items
      applyItems(mergeClusters(daemonItems, nowUnix()))
      if event.newData: linkAck(event.upTo)   # the items are in memory: acknowledge exactly that far

# ------------------------------------------------------------------ theme

proc systemDark(): bool =
  ## Windows' "app mode" (Settings > Personalization > Colors); dark when the value is missing (old builds).
  var value: DWORD = 0
  var size: DWORD = 4
  var key = toWz("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
  var name = toWz("AppsUseLightTheme")
  if RegGetValueW(HKEY_CURRENT_USER, wp(key), wp(name), RRF_RT_REG_DWORD, nil, addr value, addr size) != 0: return true
  value == 0

proc applyTheme(force = false) =
  let dark = case cfg.theme
             of tmSystem: systemDark()
             of tmDark: true
             of tmLight: false
  if not force and dark == pal.dark: return
  pal = paletteFor(dark)
  if hwnd != 0:
    var flag: BOOL = if dark: TRUE else: FALSE
    DwmSetWindowAttribute(hwnd, 20, addr flag, 4)          # DWMWA_USE_IMMERSIVE_DARK_MODE (the title/backdrop mood)
    draw()

# ------------------------------------------------------------------ window

proc setPinned(pinned: bool) =
  st.isPinnedTop = pinned
  SetWindowPos(hwnd, if pinned: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc saveSeenIfDirty() =
  if seenDirty:
    saveSeen(seen, nowUnix())
    seenDirty = false

proc linkConfig(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: appDir(), intervalMinutes: cfg.refreshMin, maxAgeDays: 0,
             setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(feedList),
             hwnd: int(hwnd), msg: WM_FEEDLINK)

proc settingsSaved(settings: Settings, feedsText: string, never: bool) =
  let newList = parseFeedLines(feedsText)
  let listChanged = newList != feedList
  let relink = listChanged or never != feedDaemonNever() or settings.refreshMin != cfg.refreshMin
  cfg = settings
  saveSettings(settings)
  st.rotationIntervalSec = settings.rotateSec
  if not st.isHovered: startRotation()
  SetTimer(hwnd, TIMER_REFRESH, UINT(settings.refreshMin * 60_000), nil)
  applyTheme(force = true)
  if listChanged:
    feedList = newList
    var kept: seq[HeadlineItem]    # stories of removed feeds go (daemon mode keeps them in memory)
    for item in daemonItems:
      for feed in feedList:
        if feed.name == item.publisher: kept.add item; break
    daemonItems = kept
    applyItems(mergeClusters(daemonItems, nowUnix()))
    if feedList.len == 0:           # nothing left to show
      st.headlines = @[]
      st.currentIndex = -1
      curItem = placeholder()
      draw()
  if listChanged or never != feedDaemonNever(): saveFeeds(feedList, never)
  if relink:
    restartLink(linkConfig())
    if listChanged: linkSetFeeds(toEntries(feedList))

proc showSettings() =
  var text = ""
  for feed in feedList: text.add feed.name & " | " & feed.url & "\n"
  openSettings(hwnd, scale, cfg, text, feedDaemonNever(), settingsSaved)

proc showMenu() =
  let menu = CreatePopupMenu()
  let items = [("Pin on top", IDM_PIN), ("Next headline", IDM_NEXT), ("Open article", IDM_OPEN),
               ("Refresh now", IDM_REFRESH), ("Settings…", IDM_SETTINGS), ("Quit", IDM_QUIT)]
  for (label, id) in items:
    var w = toWz(label)
    var flags: UINT = MF_STRING
    if id == IDM_PIN and st.isPinnedTop: flags = flags or MF_CHECKED
    AppendMenuW(menu, flags, UINT_PTR(id), wp(w))
  if feedStatus.len > 0:
    var label = toWz(feedStatus)
    AppendMenuW(menu, MF_SEPARATOR, 0, nil)
    AppendMenuW(menu, MF_STRING or MF_GRAYED, 0, wp(label))   # which way fetches: daemon or own
  var point: POINT
  GetCursorPos(addr point)
  SetForegroundWindow(hwnd)
  TrackPopupMenu(menu, TPM_RIGHTBUTTON, point.x, point.y, 0, hwnd, nil)
  DestroyMenu(menu)

proc onMouseMove(x, y: int32) =
  if not st.isHovered:
    st.isHovered = true
    KillTimer(hwnd, TIMER_ROTATE)
    KillTimer(hwnd, TIMER_RESUME)
    expandDir = 1
    ensureAnim()
  if not trackingLeave:
    var tme = TTRACKMOUSEEVENT(cbSize: sizeof(TTRACKMOUSEEVENT).DWORD, dwFlags: TME_LEAVE, hwndTrack: hwnd)
    TrackMouseEvent(addr tme)
    trackingLeave = true
  let b = btnRect()
  let dx = float32(x) / scale
  let dy = float32(y) / scale
  let hot = expandP > 0.5 and dx >= b.left and dx <= b.right and dy >= b.top and dy <= b.bottom
  if hot != btnHot:
    btnHot = hot
    draw()

proc wndProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    BeginPaint(h, addr paintStruct)
    draw()
    EndPaint(h, addr paintStruct)
    return 0
  of WM_SIZE:
    if gpu.deviceContext != nil:
      if not resizeGpu(gpu, LOWORD(lParam).int32, HIWORD(lParam).int32): releaseGpu(gpu)
    return 0
  of WM_MOUSEMOVE:
    let x = GET_X_LPARAM(lParam).int32
    let y = GET_Y_LPARAM(lParam).int32
    onMouseMove(x, y)
    if dragging:
      var point: POINT
      GetCursorPos(addr point)
      let dx = point.x - dragCursor.x
      let dy = point.y - dragCursor.y
      if abs(dx) > 3 or abs(dy) > 3: dragMoved = true
      if dragMoved:
        SetWindowPos(h, 0, dragWin.x + dx, dragWin.y + dy, 0, 0, SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)
    return 0
  of WM_MOUSELEAVE:
    trackingLeave = false
    if dragging: return 0
    st.isHovered = false
    btnHot = false
    expandDir = -1
    SetTimer(h, TIMER_RESUME, 2000, nil)
    ensureAnim()
    return 0
  of WM_LBUTTONDOWN:
    dragging = true
    dragMoved = false
    GetCursorPos(addr dragCursor)
    var rect: RECT
    GetWindowRect(h, addr rect)
    dragWin = POINT(x: rect.left, y: rect.top)
    SetCapture(h)
    return 0
  of WM_LBUTTONUP:
    if dragging:
      dragging = false
      ReleaseCapture()
      if dragMoved:
        var rect: RECT
        GetWindowRect(h, addr rect)
        baseY = int32(baseFromWindow(rect.top, rect.bottom - rect.top, int32(H0 * scale + 0.5), flipUp))
        applyLayout()
        saveWindowState()
      elif st.currentIndex in 0 ..< st.headlines.len:
        openUrl(st.headlines[st.currentIndex].url)
      # pointer may have left the window while captured
      var pinPoint: POINT
      GetCursorPos(addr pinPoint)
      var windowRect: RECT
      GetWindowRect(h, addr windowRect)
      if PtInRect(addr windowRect, pinPoint) == 0:
        SendMessage(h, WM_MOUSELEAVE, 0, 0)
    return 0
  of WM_RBUTTONUP:
    showMenu()
    return 0
  of WM_SETCURSOR:
    if LOWORD(lParam) == HTCLIENT:
      SetCursor(LoadCursor(0, if btnHot: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IDM_PIN:
      setPinned(not st.isPinnedTop)
      saveWindowState()
    of IDM_NEXT: nextHeadline()
    of IDM_OPEN:
      if st.currentIndex in 0 ..< st.headlines.len: openUrl(st.headlines[st.currentIndex].url)
    of IDM_REFRESH:
      if linkBuiltinActive(): startFetch(true) else: linkRefresh()
    of IDM_SETTINGS: showSettings()
    of IDM_QUIT: DestroyWindow(h)
    else: discard
    return 0
  of WM_TIMER:
    case wParam.int
    of TIMER_ANIM: onAnimTick()
    of TIMER_ROTATE:
      if not st.isHovered: nextHeadline()
    of TIMER_RESUME:
      KillTimer(h, TIMER_RESUME)
      if not st.isHovered: startRotation()
    of TIMER_THEME: applyTheme()   # polled: follows the system's light/dark choice
    of TIMER_REFRESH:
      saveSeenIfDirty()
      if linkBuiltinActive(): startFetch()   # in daemon mode the daemon fetches
    else: discard
    return 0
  of WM_FETCHED:
    applyFetched()
    return 0
  of WM_FEEDLINK:
    onFeedLink()
    return 0
  of WM_ENDSESSION:
    if wParam != 0:   # logoff / shutdown: the process ends without WM_DESTROY
      saveSeenIfDirty()
      saveWindowState()
    return 0
  of WM_DESTROY:
    stopLink()   # the thread only; the daemon keeps serving GlanceNews
    saveWindowState()
    saveSeenIfDirty()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProc(h, msg, wParam, lParam)

# ------------------------------------------------------------------ backdrop

type
  AccentPolicy = object
    state, flags: int32
    gradient: uint32
    animId: int32
  WinCompAttrData = object
    attr: int32
    data: pointer
    size: csize_t

proc osBuild(): int =
  type RtlGetVersionT = proc(versionInfo: ptr OSVERSIONINFOW): int32 {.stdcall.}
  var ntdll = toWz("ntdll.dll")
  let module = GetModuleHandleW(wp(ntdll))
  let f = cast[RtlGetVersionT](GetProcAddress(module, "RtlGetVersion"))
  if f == nil: return 0
  var versionInfo: OSVERSIONINFOW
  versionInfo.dwOSVersionInfoSize = sizeof(versionInfo).DWORD
  discard f(addr versionInfo)
  int(versionInfo.dwBuildNumber)

proc applyBackdrop() =
  var dark: BOOL = if pal.dark: TRUE else: FALSE
  DwmSetWindowAttribute(hwnd, 20, addr dark, 4)           # DWMWA_USE_IMMERSIVE_DARK_MODE
  if osBuild() >= 22621:
    win11Backdrop = true
    var margins = MARGINS(cxLeftWidth: -1, cxRightWidth: -1, cyTopHeight: -1, cyBottomHeight: -1)
    DwmExtendFrameIntoClientArea(hwnd, addr margins)
    var corner: int32 = 2                                  # DWMWCP_ROUND
    DwmSetWindowAttribute(hwnd, 33, addr corner, 4)
    var kind: int32 = 3                                    # DWMSBT_TRANSIENTWINDOW (acrylic)
    DwmSetWindowAttribute(hwnd, 38, addr kind, 4)          # DWMWA_SYSTEMBACKDROP_TYPE
  else:
    # Blur-behind, not acrylic: acrylic turns into a flat colour on an unfocused window.
    var user32 = toWz("user32.dll")
    let u32 = GetModuleHandleW(wp(user32))
    type SetWCA = proc(h: HWND, data: ptr WinCompAttrData): BOOL {.stdcall.}
    let f = cast[SetWCA](GetProcAddress(u32, "SetWindowCompositionAttribute"))
    if f != nil:
      var pol = AccentPolicy(state: 3)                     # ACCENT_ENABLE_BLURBEHIND
      var data = WinCompAttrData(attr: 19, data: addr pol, size: sizeof(pol).csize_t)
      discard f(hwnd, addr data)

proc main() =
  SetProcessDPIAware()
  let screenDc = GetDC(0)
  scale = float32(GetDeviceCaps(screenDc, LOGPIXELSX)) / 96'f32
  ReleaseDC(0, screenDc)
  cfg = loadSettings()
  st.rotationIntervalSec = cfg.rotateSec
  seen = loadSeen(nowUnix())
  applyTheme(force = true)
  own.statePath = appDir() / "feedstate.json"
  feedList = loadFeeds()

  fHeadline = createFormat("Segoe UI", true, 14, false, true)
  fMeta = createFormat("Segoe UI", false, 10.5, false)
  fSummary = createFormat("Segoe UI", false, 11.5, false, true)
  fPill = createFormat("Segoe UI", false, 10, true)
  fButton = createFormat("Segoe UI", true, 10.5, true)
  if fHeadline == nil or fMeta == nil or fSummary == nil: quit(1)

  let hInst = GetModuleHandleW(nil)
  var cls = toWz("GlanceNewsWnd")
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = sizeof(windowClass).UINT
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = hInst
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.lpszClassName = wp(cls)
  RegisterClassExW(addr windowClass)

  let saved = loadState()
  st.isPinnedTop = saved.pinned
  let area = workArea()
  var x = area.right - int32(WinW * scale) - int32(24 * scale)
  var y = area.top + int32(24 * scale)
  if saved.valid and saved.x >= GetSystemMetrics(SM_XVIRTUALSCREEN) and
     saved.x < GetSystemMetrics(SM_XVIRTUALSCREEN) + GetSystemMetrics(SM_CXVIRTUALSCREEN) - 40 and
     saved.y >= GetSystemMetrics(SM_YVIRTUALSCREEN) and
     saved.y < GetSystemMetrics(SM_YVIRTUALSCREEN) + GetSystemMetrics(SM_CYVIRTUALSCREEN) - 40:
    x = saved.x.int32
    y = saved.y.int32
  baseY = y

  var title = toWz("GlanceNews")
  # WS_EX_NOREDIRECTIONBITMAP: the window content is the DirectComposition swapchain
  var exStyle: DWORD = WS_EX_TOOLWINDOW or WS_EX_NOREDIRECTIONBITMAP
  if st.isPinnedTop: exStyle = exStyle or WS_EX_TOPMOST
  hwnd = CreateWindowExW(exStyle, wp(cls), wp(title), DWORD(WS_POPUP), x, y,
                         int32(WinW * scale + 0.5), int32(H0 * scale + 0.5), 0, 0, hInst, nil)
  if hwnd == 0: quit(1)
  applyBackdrop()
  if not win11Backdrop:
    SetWindowRgn(hwnd, CreateRoundRectRgn(0, 0, int32(WinW * scale) + 1, int32(H0 * scale) + 1,
                                          int32(Radius * 2 * scale), int32(Radius * 2 * scale)), TRUE)
  ShowWindow(hwnd, SW_SHOWNOACTIVATE)
  curItem = placeholder()
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(linkConfig())
  startRotation()
  SetTimer(hwnd, TIMER_REFRESH, UINT(cfg.refreshMin * 60_000), nil)
  SetTimer(hwnd, TIMER_THEME, 2000, nil)
  draw()

  var m: MSG
  while GetMessage(addr m, 0, 0, 0) > 0:
    if settingsMessage(m): continue
    TranslateMessage(addr m)
    DispatchMessage(addr m)

main()
