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

proc ageText(t: int64): string =
  if t <= 0: return ""
  let m = (nowUnix() - t) div 60
  if m < 1: " • gerade eben"
  elif m < 60: " • vor " & $m & "m"
  elif m < 48 * 60: " • vor " & $(m div 60) & "h"
  else: " • vor " & $(m div 1440) & "d"

proc metaOf(it: HeadlineItem): string = it.publisher & ageText(it.pubTime)

proc col(r, g, b, a: float32): ColorF = ColorF(r: r, g: g, b: b, a: a)

proc pc(c: Color, alpha = 1.0): ColorF =
  ## A palette colour with an extra alpha factor.
  ColorF(r: c.r.float32, g: c.g.float32, b: c.b.float32, a: float32(c.a * alpha))

proc accentColor(p: PriorityLevel): ColorF =
  case p
  of plBreaking: col(1.0, 0.40, 0.15, 1)
  of plHigh: col(0.25, 0.55, 1.0, 1)
  else: col(0.60, 0.60, 0.64, 1)

proc heightDip(): float32 = float32(heightAt(expandP.float))

proc popOff(): float32 = float32(popoverOffset(flipUp))   ## flipped: the popover sits above the header

proc btnRect(): RectF =
  let b = buttonBox(flipUp)
  RectF(left: float32(b.left), top: float32(b.top), right: float32(b.right), bottom: float32(b.bottom))

proc openUrl(u: string) =
  if not (u.startsWith("http://") or u.startsWith("https://")): return
  var w = toWz(u)
  var op = toWz("open")
  discard ShellExecuteW(0, wp(op), wp(w), nil, nil, SW_SHOWNORMAL)

proc saveWindowState() =
  var r: RECT
  GetWindowRect(hwnd, addr r)
  saveState(SavedState(x: r.left, y: baseY, pinned: st.isPinnedTop, valid: true))

# ------------------------------------------------------------------ rendering

proc setColor(b: ComP, c: ColorF) =
  ## ID2D1SolidColorBrush::SetColor (slot 8)
  var cc = c
  slot(b, 8, proc(self: ComP, c: ptr ColorF) {.stdcall.})(b, addr cc)

proc setEllipsis(layout: ComP) =
  ## Trailing "…" when the text overflows its box (IDWriteTextFormat::SetTrimming, slot 9;
  ## IDWriteFactory::CreateEllipsisTrimmingSign, slot 20). A layout is-a text format.
  let f = dwriteFactory()
  var sign: ComP
  if slot(f, 20, proc(self: ComP, fmt: ComP, o: ptr ComP): Hr {.stdcall.})(f, layout, addr sign) >= 0:
    var tr: array[3, uint32] = [1'u32, 0, 0]   # DWRITE_TRIMMING_GRANULARITY_CHARACTER
    discard slot(layout, 9, proc(self: ComP, t: ptr array[3, uint32], sign: ComP): Hr {.stdcall.})(
      layout, addr tr, sign)
    release(sign)

proc drawText(s: string, fmt: ComP, x, y, w, h: float32, brush: ComP) =
  if s.len == 0: return
  var l = createLayout(fmt, toWz(s), w, h)
  if l == nil: return
  setEllipsis(l)
  drawLayout(gpu.deviceContext, x, y, l, brush)
  release(l)

proc textWidth(s: string, fmt: ComP): float32 =
  var l = createLayout(fmt, toWz(s), 400, 24)
  if l == nil: return float32(s.len) * 6
  result = metrics(l).widthIncludingTrailingWhitespace
  release(l)

proc brushColors(): seq[ColorF] =
  @[col(1, 1, 1, 1), col(0.25, 0.55, 1, 1), col(1, 1, 1, 0.09), col(1, 1, 1, 0.14), col(1, 1, 1, 0.22)]

proc ensureGpu(): bool =
  if gpu.deviceContext != nil: return true
  var r: RECT
  GetClientRect(hwnd, addr r)
  if not initGpu(gpu, hwnd, max(1, r.right), max(1, r.bottom), brushColors()): return false
  let ctx = gpu.deviceContext
  # ID2D1RenderTarget::SetDpi (slot 51): draw in DIPs, the swapchain is in device pixels
  slot(ctx, 51, proc(self: ComP, dx, dy: float32) {.stdcall.})(ctx, 96'f32 * scale, 96'f32 * scale)
  true

proc drawHeader(it: HeadlineItem, dy, alpha: float32) =
  if alpha <= 0.001: return
  let ink = gpu.brushes[brInk]
  setColor(ink, pc(pal.ink, alpha))
  drawText(it.title, fHeadline, 16, 7 + dy, WinW - 28, 40, ink)   # two lines
  setColor(ink, pc(pal.meta, alpha))
  drawText(metaOf(it), fMeta, 16, 49 + dy, WinW - 28, 16, ink)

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
  let hy = float32(headerOffset(flipUp, h.float))   # header offset: at the bottom edge when flipped
  pushClip(ctx, 4, hy, WinW, hy + H0)
  if morphing:
    let t = clamp01(float32(tick() - morphStart) / float32(MorphMs))
    let e = easeOutCubic(t)
    drawHeader(prevItem, hy - SlidePx * e, 1 - e)
    drawHeader(shown, hy + SlidePx * (1 - e), e)
  else:
    drawHeader(shown, hy, 1)
  popClip(ctx)

  # popover content
  if expandP > 0.02:
    let a = clamp01((expandP - 0.1) / 0.9)
    let o = popOff()
    pushClip(ctx, 4, H0 - 2 + o, WinW, h + o)
    # summary card
    fillRoundedRect(ctx, 10, 66 + o, WinW - 10, 118 + o, 10, gpu.brushes[brGlass])
    strokeRoundedRect(ctx, 10.5, 66.5 + o, WinW - 10.5, 117.5 + o, 10, gpu.brushes[brRim])
    setColor(ink, pc(pal.summary, a))
    drawText(shown.summary, fSummary, 18, 71 + o, WinW - 36, 44, ink)
    var x = 16'f32
    let b = btnRect()
    for i, p in shown.publishers:
      if i >= 3: break
      let w = textWidth(p, fPill) + 18
      if x + w > b.left - 6: break
      fillRoundedRect(ctx, x, 124 + o, x + w, 144 + o, 10, gpu.brushes[brGlass])
      strokeRoundedRect(ctx, x + 0.5, 124.5 + o, x + w - 0.5, 143.5 + o, 10, gpu.brushes[brRim])
      setColor(ink, pc(pal.pillText, a))
      drawText(p, fPill, x, 124 + o, w, 20, ink)
      x += w + 6
    let ac = accentColor(plHigh)
    setColor(accent, col(ac.r, ac.g, ac.b, a * (if btnHot: 1.0 else: 0.82)))
    fillRoundedRect(ctx, b.left, b.top, b.right, b.bottom, 12, accent)
    setColor(ink, col(1, 1, 1, a))
    drawText("Read More", fButton, b.left, b.top, b.right - b.left, b.bottom - b.top, ink)
    popClip(ctx)

  if gpu.endDrawFrame() < 0:
    releaseGpu(gpu)          # device lost / target invalid: rebuilt on the next draw
  else:
    discard gpu.presentFrame()

proc applyLayout() =
  let hpx = int32(heightDip() * scale + 0.5)
  let wpx = int32(WinW * scale + 0.5)
  var r: RECT
  GetWindowRect(hwnd, addr r)
  let wa = workArea()
  let h0px = int32(H0 * scale + 0.5)
  let fullPx = int32(H1 * scale + 0.5)
  # expanded, the widget would leave the work area at the bottom: grow upwards (header stays put) if there is room
  flipUp = flipsUp(baseY, fullPx, h0px, wa.top, wa.bottom)
  let y = int32(windowTop(baseY, hpx, h0px, flipUp, wa.top, wa.bottom))
  if r.bottom - r.top != hpx or r.top != y:
    SetWindowPos(hwnd, 0, r.left, y, wpx, hpx, SWP_NOZORDER or SWP_NOACTIVATE)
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
  let dt = float32(now - lastTick)
  lastTick = now
  var active = false
  if morphing:
    if now - morphStart >= MorphMs.uint64: morphing = false else: active = true
  if expandDir != 0:
    expandP = clamp01(expandP + float32(expandDir) * dt / float32(ExpandMs))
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
    for it in fresh.mitems: seen.recall(it)
    st.headlines = fresh
    st.currentIndex = -1
    for i, it in st.headlines:
      if it.id == curId: st.currentIndex = i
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
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    if ev.feedsChanged and adoptDaemonFeeds(feedList, ev.feeds): saveFeeds(feedList, feedDaemonNever())
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch(true)   # the own fetching takes over
    # the first daemon event also reads what feeds.db already holds (earlier, acknowledged deliveries)
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      let (items, last) = readDaemonItems(daemonRowid, nowUnix(), feedList)
      daemonRowid = last
      daemonItems.add items
      applyItems(mergeClusters(daemonItems, nowUnix()))
      if ev.newData: linkAck(ev.upTo)   # the items are in memory: acknowledge exactly that far

# ------------------------------------------------------------------ theme

proc systemDark(): bool =
  ## Windows' "app mode" (Settings > Personalization > Colors); dark when the value is missing (old builds).
  var v: DWORD = 0
  var size: DWORD = 4
  var key = toWz("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize")
  var name = toWz("AppsUseLightTheme")
  if RegGetValueW(HKEY_CURRENT_USER, wp(key), wp(name), RRF_RT_REG_DWORD, nil, addr v, addr size) != 0: return true
  v == 0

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

proc setPinned(on: bool) =
  st.isPinnedTop = on
  SetWindowPos(hwnd, if on: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc saveSeenIfDirty() =
  if seenDirty:
    saveSeen(seen, nowUnix())
    seenDirty = false

proc linkConfig(): LinkConfig =
  LinkConfig(appId: DaemonAppId, workDir: appDir(), intervalMinutes: cfg.refreshMin, maxAgeDays: 0,
             setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(feedList),
             hwnd: int(hwnd), msg: WM_FEEDLINK)

proc settingsSaved(s: Settings, feedsText: string, never: bool) =
  let newList = parseFeedLines(feedsText)
  let listChanged = newList != feedList
  let relink = listChanged or never != feedDaemonNever() or s.refreshMin != cfg.refreshMin
  cfg = s
  saveSettings(s)
  st.rotationIntervalSec = s.rotateSec
  if not st.isHovered: startRotation()
  SetTimer(hwnd, TIMER_REFRESH, UINT(s.refreshMin * 60_000), nil)
  applyTheme(force = true)
  if listChanged:
    feedList = newList
    var kept: seq[HeadlineItem]    # stories of removed feeds go (daemon mode keeps them in memory)
    for it in daemonItems:
      for f in feedList:
        if f.name == it.publisher: kept.add it; break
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
  for f in feedList: text.add f.name & " | " & f.url & "\n"
  openSettings(hwnd, scale, cfg, text, feedDaemonNever(), settingsSaved)

proc showMenu() =
  let m = CreatePopupMenu()
  let items = [("Pin on top", IDM_PIN), ("Next headline", IDM_NEXT), ("Open article", IDM_OPEN),
               ("Refresh now", IDM_REFRESH), ("Settings…", IDM_SETTINGS), ("Quit", IDM_QUIT)]
  for (label, id) in items:
    var w = toWz(label)
    var flags: UINT = MF_STRING
    if id == IDM_PIN and st.isPinnedTop: flags = flags or MF_CHECKED
    AppendMenuW(m, flags, UINT_PTR(id), wp(w))
  if feedStatus.len > 0:
    var label = toWz(feedStatus)
    AppendMenuW(m, MF_SEPARATOR, 0, nil)
    AppendMenuW(m, MF_STRING or MF_GRAYED, 0, wp(label))   # which way fetches: daemon or own
  var p: POINT
  GetCursorPos(addr p)
  SetForegroundWindow(hwnd)
  TrackPopupMenu(m, TPM_RIGHTBUTTON, p.x, p.y, 0, hwnd, nil)
  DestroyMenu(m)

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
    var ps: PAINTSTRUCT
    BeginPaint(h, addr ps)
    draw()
    EndPaint(h, addr ps)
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
      var c: POINT
      GetCursorPos(addr c)
      let dx = c.x - dragCursor.x
      let dy = c.y - dragCursor.y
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
    var r: RECT
    GetWindowRect(h, addr r)
    dragWin = POINT(x: r.left, y: r.top)
    SetCapture(h)
    return 0
  of WM_LBUTTONUP:
    if dragging:
      dragging = false
      ReleaseCapture()
      if dragMoved:
        var r: RECT
        GetWindowRect(h, addr r)
        baseY = int32(baseFromWindow(r.top, r.bottom - r.top, int32(H0 * scale + 0.5), flipUp))
        applyLayout()
        saveWindowState()
      elif st.currentIndex in 0 ..< st.headlines.len:
        openUrl(st.headlines[st.currentIndex].url)
      # pointer may have left the window while captured
      var p: POINT
      GetCursorPos(addr p)
      var wr: RECT
      GetWindowRect(h, addr wr)
      if PtInRect(addr wr, p) == 0:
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
  type RtlGetVersionT = proc(v: ptr OSVERSIONINFOW): int32 {.stdcall.}
  var nt = toWz("ntdll.dll")
  let m = GetModuleHandleW(wp(nt))
  let f = cast[RtlGetVersionT](GetProcAddress(m, "RtlGetVersion"))
  if f == nil: return 0
  var v: OSVERSIONINFOW
  v.dwOSVersionInfoSize = sizeof(v).DWORD
  discard f(addr v)
  int(v.dwBuildNumber)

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
    var u = toWz("user32.dll")
    let u32 = GetModuleHandleW(wp(u))
    type SetWCA = proc(h: HWND, d: ptr WinCompAttrData): BOOL {.stdcall.}
    let f = cast[SetWCA](GetProcAddress(u32, "SetWindowCompositionAttribute"))
    if f != nil:
      var pol = AccentPolicy(state: 3)                     # ACCENT_ENABLE_BLURBEHIND
      var d = WinCompAttrData(attr: 19, data: addr pol, size: sizeof(pol).csize_t)
      discard f(hwnd, addr d)

proc main() =
  SetProcessDPIAware()
  let dc = GetDC(0)
  scale = float32(GetDeviceCaps(dc, LOGPIXELSX)) / 96'f32
  ReleaseDC(0, dc)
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
  var wc: WNDCLASSEXW
  wc.cbSize = sizeof(wc).UINT
  wc.lpfnWndProc = wndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.lpszClassName = wp(cls)
  RegisterClassExW(addr wc)

  let saved = loadState()
  st.isPinnedTop = saved.pinned
  let wa = workArea()
  var x = wa.right - int32(WinW * scale) - int32(24 * scale)
  var y = wa.top + int32(24 * scale)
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
