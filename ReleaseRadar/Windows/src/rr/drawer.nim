## The notification drawer: a borderless, always-on-top popup that is created once (hidden) and then only
## shown/hidden, so opening it costs one SetWindowPos plus one repaint. Painted with Direct2D + DirectWrite
## from the pure model in `view.nim`; it repaints only after input or new data, so it costs nothing while idle.
import std/[strutils, times]
import winim/lean
import win32/[com, d2d, dwrite]
import classify, store, view, trace

type
  Fonts = object
    header, app, title, body, small, chip, button, hint, detailTitle: Com

  Drawer* = ref object
    hwnd*: HWND
    canvas: Canvas
    dw: DWrite
    fonts: Fonts
    v*: View
    dpi: float32
    hiddenAt: uint64                 ## GetTickCount64 of the last hide (see `toggle`)
    maxDetail: float32
    onAction*: proc (a: Action) {.closure.}
    onHidden*: proc () {.closure.}   ## after the drawer was hidden (main trims the working set)
    lastOpenMs*: float               ## show -> first frame presented, for the < 15 ms target
    lastPaintMs*: float              ## of that, the time spent in the paint itself
    shownOn: HMONITOR                ## monitor the window was last sized for (skips the re-parking in `show`)
    pendingOpen: int64               ## QueryPerformanceCounter at show, 0 = not measuring

const
  ClassName = "ReleaseRadarDrawer"
  Bg = 0x14171C'u32
  CardBg = 0x1D2128'u32
  CardHover = 0x232932'u32
  CardSel = 0x2A3340'u32
  Accent = 0x4C9AFF'u32
  TextHi = 0xE6E9EE'u32
  TextLo = 0x8B93A1'u32
  Line = 0x2B313B'u32
  NoTag = 0x4A5260'u32

var inst: Drawer

proc getDpiForWindow(h: HWND): uint32 {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}
proc dwmSetAttr(h: HWND, attr: DWORD, value: pointer, size: DWORD): int32
  {.stdcall, dynlib: "dwmapi", importc: "DwmSetWindowAttribute".}

type
  SetU32Proc = proc(self: Com, v: uint32): int32 {.stdcall.}

func tagColor(tag: Tag): uint32 =
  case tag
  of tgSecurity: 0xE5484D'u32
  of tgBreaking: 0xF5A524'u32
  of tgFeature: 0x30A46C'u32
  of tgBugfix: 0x3E8EF7'u32

func primaryColor(tags: TagSet): uint32 = (if tags.card == 0: NoTag else: tagColor(primary(tags)))

proc align(format: Com, horizontal, vertical: uint32, wrap: bool) =
  ## IDWriteTextFormat: SetTextAlignment = 3, SetParagraphAlignment = 4, SetWordWrapping = 5.
  discard cast[SetU32Proc](format.vtbl[3])(format, horizontal)
  discard cast[SetU32Proc](format.vtbl[4])(format, vertical)
  discard cast[SetU32Proc](format.vtbl[5])(format, if wrap: 0 else: 1)

proc makeFonts(dwrite: DWrite): Fonts =
  const face = "Segoe UI"
  result.header = dwrite.textFormat(face, 18, WeightSemiBold)
  result.app = dwrite.textFormat(face, 13, WeightSemiBold)
  result.title = dwrite.textFormat(face, 13)
  result.body = dwrite.textFormat(face, 11.5)
  result.small = dwrite.textFormat(face, 10.5)
  result.chip = dwrite.textFormat(face, 9.5, WeightSemiBold)
  result.button = dwrite.textFormat(face, 12, WeightSemiBold)
  result.hint = dwrite.textFormat(face, 10)
  result.detailTitle = dwrite.textFormat(face, 17, WeightSemiBold)
  result.header.align(0, 0, false)
  result.app.align(0, 0, false)
  result.title.align(0, 0, false)
  result.body.align(0, 0, true)
  result.small.align(1, 0, false)       # trailing: ages, right-aligned
  result.chip.align(2, 2, false)        # centered both ways
  result.button.align(2, 2, false)
  result.hint.align(0, 0, false)
  result.detailTitle.align(0, 0, true)

proc invalidate(drawer: Drawer) = discard InvalidateRect(drawer.hwnd, nil, FALSE)

proc toDip(drawer: Drawer, px: int): float32 = px.float32 * 96'f32 / drawer.dpi

# ---- painting -------------------------------------------------------------------------------------------

proc chip(canvas: Canvas, fonts: Fonts, x, y: float32, text: string, col: uint32, filled: bool): float32 =
  ## A tag chip; returns its width.
  let w = 16 + 6.4'f32 * text.len.float32
  let bounds = rect(x, y, x + w, y + 18)
  if filled:
    canvas.fillRound(bounds, 9, rgb8(col))
    canvas.drawText(text, fonts.chip, bounds, rgb8(0x0E1014'u32))
  else:
    canvas.fillRound(bounds, 9, rgb8(col, 0.22))
    canvas.drawText(text, fonts.chip, bounds, rgb8(col))
  w

proc button(canvas: Canvas, fonts: Fonts, bounds: Box, text: string, hot: bool) =
  let boxRect = rect(bounds.l, bounds.t, bounds.r, bounds.b)
  canvas.fillRound(boxRect, 6, if hot: rgb8(Accent) else: rgb8(CardSel))
  canvas.drawText(text, fonts.button, boxRect, if hot: rgb8(0x0E1014'u32) else: rgb8(TextHi))

proc paintHeader(drawer: Drawer) =
  let canvas = drawer.canvas
  let f = drawer.fonts
  canvas.fillRect(rect(0, 0, DrawerW, HeaderH), rgb8(Bg))
  if drawer.v.mode == vmDetail:
    let buttons = backRect()
    canvas.button(f, buttons, "‹ Back", false)
    return
  canvas.drawText("ReleaseRadar", f.header, rect(Pad, 8, 240, 34), rgb8(TextHi))
  let n = drawer.v.shown.len
  let sub = if drawer.v.showHistory: $n & " releases (history)" elif n == 1: "1 pending update" else: $n & " pending updates"
  canvas.drawText(sub, f.body, rect(Pad, 32, 240, 50), rgb8(TextLo))
  let h = historyRect()
  canvas.button(f, h, if drawer.v.showHistory: "Pending" else: "History", false)
  let markAll = markAllRect()
  canvas.button(f, markAll, "Mark all seen", false)

proc paintFilters(drawer: Drawer) =
  let canvas = drawer.canvas
  for tag in Tag:
    let bounds = chipRect(tag)
    let active = tag in drawer.v.filter
    let col = tagColor(tag)
    let boxRect = rect(bounds.l, bounds.t, bounds.r, bounds.b)
    canvas.fillRound(boxRect, 12, if active: rgb8(col) else: rgb8(col, 0.16))
    let label = $tag & "  " & $drawer.v.countWith(tag)
    canvas.drawText(label, drawer.fonts.chip, boxRect, if active: rgb8(0x0E1014'u32) else: rgb8(col))

proc paintCard(drawer: Drawer, k: int, now: int64) =
  let canvas = drawer.canvas
  let f = drawer.fonts
  let rel = drawer.v.all[drawer.v.shown[k]]
  let bounds = drawer.v.cardRect(k)
  let background = if k == drawer.v.sel: CardSel elif k == drawer.v.hover: CardHover else: CardBg
  canvas.fillRound(rect(bounds.l, bounds.t, bounds.r, bounds.b), 8, rgb8(background))
  if k == drawer.v.sel: canvas.strokeRect(rect(bounds.l + 0.5, bounds.t + 0.5, bounds.r - 0.5, bounds.b - 0.5), 1, rgb8(Accent, 0.6))
  canvas.fillRect(rect(bounds.l, bounds.t + 10, bounds.l + 4, bounds.b - 10), rgb8(primaryColor(rel.tags), if rel.seen: 0.4 else: 1.0))
  let x = bounds.l + 16
  let head = if rel.version.len > 0 and rel.version notin rel.title: rel.appName & "  " & rel.version else: rel.appName
  canvas.drawText(head, f.app, rect(x, bounds.t + 9, bounds.r - 86, bounds.t + 29), rgb8(TextHi))
  canvas.drawText(ageText(rel.published, now), f.small, rect(bounds.r - 86, bounds.t + 11, bounds.r - 12, bounds.t + 29), rgb8(TextLo))
  var cx = x
  for tag in Tag:
    if tag in rel.tags: cx += canvas.chip(f, cx, bounds.t + 33, $tag, tagColor(tag), true) + 5
  canvas.drawText(rel.title, f.title, rect(x, bounds.t + 57, bounds.r - 12, bounds.t + 77), rgb8(if rel.seen: TextLo else: TextHi))
  canvas.pushClip(rect(x, bounds.t + 80, bounds.r - 12, bounds.b - 6))
  canvas.drawText(preview(rel.body, 190), f.body, rect(x, bounds.t + 80, bounds.r - 12, bounds.b - 6), rgb8(TextLo))
  canvas.popClip()

proc paintList(drawer: Drawer) =
  let canvas = drawer.canvas
  let now = nowUnix()
  canvas.pushClip(rect(0, listTop(), DrawerW, listBottom()))
  for k in 0 ..< drawer.v.shown.len:
    let bounds = drawer.v.cardRect(k)
    if bounds.b < listTop() or bounds.t > listBottom(): continue
    drawer.paintCard(k, now)
  if drawer.v.shown.len == 0:
    let msg = if drawer.v.all.len == 0: "All caught up" else: "No release matches the filter"
    canvas.drawText(msg, drawer.fonts.title, rect(0, listTop() + 120, DrawerW, listTop() + 150), rgb8(TextLo))
  canvas.popClip()

proc paintDetail(drawer: Drawer) =
  let canvas = drawer.canvas
  let f = drawer.fonts
  let i = drawer.v.selected
  if i < 0: return
  let rel = drawer.v.all[i]
  let viewport = detailViewport()
  let w = viewport.r - viewport.l
  canvas.pushClip(rect(viewport.l, viewport.t, viewport.r, viewport.b))
  var y = viewport.t + 4 - drawer.v.detailScroll
  let head = rel.appName & (if rel.version.len > 0: "  ·  " & rel.version else: "")
  canvas.drawText(head, f.app, rect(viewport.l, y, viewport.r, y + 20), rgb8(TextLo))
  y += 26
  var titleLayout = drawer.dw.textLayout(rel.title, f.detailTitle, w, 1000)
  canvas.drawLayout(viewport.l, y, titleLayout, rgb8(TextHi))
  y += titleLayout.measure.h + 8
  comRelease(titleLayout)
  var cx = viewport.l
  for tag in Tag:
    if tag in rel.tags: cx += canvas.chip(f, cx, y, $tag, tagColor(tag), true) + 5
  let stamp = fromUnix(rel.published).local.format("yyyy-MM-dd HH:mm") & "  ·  " & ageText(rel.published, nowUnix())
  canvas.drawText(stamp, f.small, rect(viewport.r - 200, y, viewport.r, y + 18), rgb8(TextLo))
  y += 30
  canvas.fillRect(rect(viewport.l, y, viewport.r, y + 1), rgb8(Line))
  y += 10
  let text = if rel.body.len > 0: rel.body else: "(the feed carries no changelog text — use Open release)"
  var bodyLayout = drawer.dw.textLayout(text, f.body, w, 100000)
  canvas.drawLayout(viewport.l, y, bodyLayout, rgb8(if rel.body.len > 0: TextHi else: TextLo))
  let total = (y + drawer.v.detailScroll - viewport.t) + bodyLayout.measure.h + 12
  comRelease(bodyLayout)
  drawer.maxDetail = max(0, total - (viewport.b - viewport.t))
  canvas.popClip()
  let buttons = detailButtons()
  canvas.button(f, buttons[0], "Open (Enter)", true)
  canvas.button(f, buttons[1], "Diff (D)", false)
  canvas.button(f, buttons[2], "Seen (Space)", false)

proc paintFooter(drawer: Drawer) =
  let canvas = drawer.canvas
  canvas.fillRect(rect(0, listBottom(), DrawerW, DrawerH), rgb8(Bg))
  let hint = if drawer.v.mode == vmList: "↑↓ select   Enter open   → details   D diff   Space seen   A all   1–4 filter"
             else: "Enter open   D diff   Space mark seen   ← back   Esc"
  canvas.drawText(hint, drawer.fonts.hint, rect(Pad, listBottom() + 8, DrawerW - Pad, DrawerH), rgb8(TextLo))

proc qpcMs(since: int64): float =
  var now, freq: LARGE_INTEGER
  QueryPerformanceCounter(addr now)
  QueryPerformanceFrequency(addr freq)
  float(now.QuadPart - since) * 1000.0 / float(freq.QuadPart)

proc paint(drawer: Drawer) =
  trace("paint begin")
  let canvas = drawer.canvas
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  canvas.beginDraw()
  canvas.clear(rgb8(Bg))
  if drawer.v.mode == vmList:
    drawer.paintFilters()
    drawer.paintList()
  else:
    drawer.paintDetail()
  drawer.paintHeader()
  drawer.paintFooter()
  canvas.strokeRect(rect(0.5, 0.5, DrawerW - 0.5, DrawerH - 0.5), 1, rgb8(Line))   # the window has no frame or shadow
  let drawResult = canvas.endDraw()
  if drawResult == RecreateTarget:
    canvas.recreate()
    drawer.invalidate()
  drawer.lastPaintMs = qpcMs(t0)
  trace("paint end")
  if drawer.pendingOpen != 0:
    drawer.lastOpenMs = qpcMs(drawer.pendingOpen)
    drawer.pendingOpen = 0

# ---- window ---------------------------------------------------------------------------------------------

proc dispatch(drawer: Drawer, action: Action) =
  case action.kind
  of akNone: discard
  of akRedraw: drawer.invalidate()
  of akClose: ShowWindow(drawer.hwnd, SW_HIDE)
  else:
    if drawer.onAction != nil: drawer.onAction(action)
    drawer.invalidate()

proc isVisible*(drawer: Drawer): bool = IsWindowVisible(drawer.hwnd) != 0

proc hide*(drawer: Drawer) =
  if drawer.isVisible:
    ShowWindow(drawer.hwnd, SW_HIDE)
    drawer.hiddenAt = uint64(GetTickCount64())
    if drawer.onHidden != nil: drawer.onHidden()

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let drawer = inst
  if drawer == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(hwnd, addr paintStruct)
    if drawer.canvas != nil and drawer.canvas.ready: drawer.paint()
    discard EndPaint(hwnd, addr paintStruct)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_ACTIVATE:
    if LOWORD(wParam) == WA_INACTIVE: drawer.hide()
    return 0
  of WM_KEYDOWN:
    drawer.dispatch(drawer.v.key(int(wParam)))
    return 0
  of WM_MOUSEMOVE:
    let k = drawer.v.hit(drawer.toDip(GET_X_LPARAM(lParam)), drawer.toDip(GET_Y_LPARAM(lParam)))
    let hover = if k.kind == hkCard and drawer.v.mode == vmList: k.index else: -1
    if hover != drawer.v.hover:
      drawer.v.hover = hover
      drawer.invalidate()
    return 0
  of WM_LBUTTONDOWN:
    let h = drawer.v.hit(drawer.toDip(GET_X_LPARAM(lParam)), drawer.toDip(GET_Y_LPARAM(lParam)))
    drawer.dispatch(drawer.v.click(h))
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(GET_WHEEL_DELTA_WPARAM(wParam)) / 120'f32
    drawer.v.scrollBy(-notches * 64)
    drawer.v.detailScroll = min(drawer.v.detailScroll, drawer.maxDetail)
    drawer.v.hover = -1
    drawer.invalidate()
    return 0
  of WM_DESTROY:
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc newDrawer*(onAction: proc (action: Action)): Drawer =
  ## Creates the hidden window and the Direct2D/DirectWrite resources. Raises GfxError if Direct2D is missing.
  result = Drawer(v: newView(), dpi: 96, onAction: onAction)
  inst = result
  let cls = newWideCString(ClassName)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = 0
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = cls
  discard RegisterClassExW(addr windowClass)
  result.hwnd = CreateWindowExW(WS_EX_TOOLWINDOW or WS_EX_TOPMOST, cls, newWideCString("ReleaseRadar"), WS_POPUP,
                                0, 0, 100, 100, 0, 0, windowClass.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  var corner = 2'i32                    # DWMWCP_ROUND (Windows 11; ignored elsewhere)
  discard dwmSetAttr(result.hwnd, 33, addr corner, 4)
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  result.canvas = newCanvas(cast[pointer](result.hwnd), 100, 100, 96)

proc setReleases*(drawer: Drawer, rels: seq[Release]) =
  drawer.v.setReleases(rels)
  if drawer.isVisible: drawer.invalidate()

proc show*(drawer: Drawer) =
  trace("show begin")
  ## Places the drawer in the bottom-right corner of the work area of the monitor under the cursor.
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr drawer.pendingOpen))
  var point: POINT
  discard GetCursorPos(addr point)
  let mon = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)
  var monitorInfo: MONITORINFO
  monitorInfo.cbSize = DWORD(sizeof(MONITORINFO))
  discard GetMonitorInfoW(mon, addr monitorInfo)
  let workArea = monitorInfo.rcWork
  let moved = mon != drawer.shownOn          # first show, or another monitor (maybe another DPI)
  if moved:
    # park the window on that monitor first: its DPI is only known once it lives there
    discard SetWindowPos(drawer.hwnd, HWND_TOPMOST, workArea.right - 100, workArea.bottom - 100, 100, 100, SWP_NOACTIVATE)
    drawer.dpi = max(getDpiForWindow(drawer.hwnd), 96'u32).float32
    drawer.shownOn = mon
  let dpi = drawer.dpi
  let w = int32(DrawerW * dpi / 96 + 0.5)
  let h = int32(DrawerH * dpi / 96 + 0.5)
  let margin = int32(12 * dpi / 96)
  if moved: drawer.canvas.resize(w.int, h.int, dpi)
  drawer.v.mode = vmList
  drawer.v.detailScroll = 0
  discard SetWindowPos(drawer.hwnd, HWND_TOPMOST, workArea.right - w - margin, workArea.bottom - h - margin, w, h, SWP_SHOWWINDOW)
  trace("SetWindowPos done")
  discard SetForegroundWindow(drawer.hwnd)
  trace("SetForegroundWindow done")
  drawer.invalidate()
  discard UpdateWindow(drawer.hwnd)
  trace("show end")

proc toggle*(drawer: Drawer) =
  ## Tray click / hotkey. A click on the tray icon deactivates (hides) the drawer just before this runs;
  ## treat that as "close" instead of reopening.
  if drawer.isVisible:
    drawer.hide()
  elif uint64(GetTickCount64()) - drawer.hiddenAt > 400:
    drawer.show()
  else:
    drawer.hiddenAt = 0

proc destroy*(drawer: Drawer) =
  drawer.canvas.destroy()
  DestroyWindow(drawer.hwnd)
