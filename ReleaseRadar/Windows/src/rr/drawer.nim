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

func tagColor(t: Tag): uint32 =
  case t
  of tgSecurity: 0xE5484D'u32
  of tgBreaking: 0xF5A524'u32
  of tgFeature: 0x30A46C'u32
  of tgBugfix: 0x3E8EF7'u32

func primaryColor(tags: TagSet): uint32 = (if tags.card == 0: NoTag else: tagColor(primary(tags)))

proc align(f: Com, horizontal, vertical: uint32, wrap: bool) =
  ## IDWriteTextFormat: SetTextAlignment = 3, SetParagraphAlignment = 4, SetWordWrapping = 5.
  discard cast[SetU32Proc](f.vtbl[3])(f, horizontal)
  discard cast[SetU32Proc](f.vtbl[4])(f, vertical)
  discard cast[SetU32Proc](f.vtbl[5])(f, if wrap: 0 else: 1)

proc makeFonts(dw: DWrite): Fonts =
  const face = "Segoe UI"
  result.header = dw.textFormat(face, 18, WeightSemiBold)
  result.app = dw.textFormat(face, 13, WeightSemiBold)
  result.title = dw.textFormat(face, 13)
  result.body = dw.textFormat(face, 11.5)
  result.small = dw.textFormat(face, 10.5)
  result.chip = dw.textFormat(face, 9.5, WeightSemiBold)
  result.button = dw.textFormat(face, 12, WeightSemiBold)
  result.hint = dw.textFormat(face, 10)
  result.detailTitle = dw.textFormat(face, 17, WeightSemiBold)
  result.header.align(0, 0, false)
  result.app.align(0, 0, false)
  result.title.align(0, 0, false)
  result.body.align(0, 0, true)
  result.small.align(1, 0, false)       # trailing: ages, right-aligned
  result.chip.align(2, 2, false)        # centered both ways
  result.button.align(2, 2, false)
  result.hint.align(0, 0, false)
  result.detailTitle.align(0, 0, true)

proc invalidate(d: Drawer) = discard InvalidateRect(d.hwnd, nil, FALSE)

proc toDip(d: Drawer, px: int): float32 = px.float32 * 96'f32 / d.dpi

# ---- painting -------------------------------------------------------------------------------------------

proc chip(c: Canvas, f: Fonts, x, y: float32, text: string, col: uint32, filled: bool): float32 =
  ## A tag chip; returns its width.
  let w = 16 + 6.4'f32 * text.len.float32
  let r = rect(x, y, x + w, y + 18)
  if filled:
    c.fillRound(r, 9, rgb8(col))
    c.drawText(text, f.chip, r, rgb8(0x0E1014'u32))
  else:
    c.fillRound(r, 9, rgb8(col, 0.22))
    c.drawText(text, f.chip, r, rgb8(col))
  w

proc button(c: Canvas, f: Fonts, r: Box, text: string, hot: bool) =
  let rr = rect(r.l, r.t, r.r, r.b)
  c.fillRound(rr, 6, if hot: rgb8(Accent) else: rgb8(CardSel))
  c.drawText(text, f.button, rr, if hot: rgb8(0x0E1014'u32) else: rgb8(TextHi))

proc paintHeader(d: Drawer) =
  let c = d.canvas
  let f = d.fonts
  c.fillRect(rect(0, 0, DrawerW, HeaderH), rgb8(Bg))
  if d.v.mode == vmDetail:
    let b = backRect()
    c.button(f, b, "‹ Back", false)
    return
  c.drawText("ReleaseRadar", f.header, rect(Pad, 8, 240, 34), rgb8(TextHi))
  let n = d.v.shown.len
  let sub = if d.v.showHistory: $n & " releases (history)" elif n == 1: "1 pending update" else: $n & " pending updates"
  c.drawText(sub, f.body, rect(Pad, 32, 240, 50), rgb8(TextLo))
  let h = historyRect()
  c.button(f, h, if d.v.showHistory: "Pending" else: "History", false)
  let m = markAllRect()
  c.button(f, m, "Mark all seen", false)

proc paintFilters(d: Drawer) =
  let c = d.canvas
  for t in Tag:
    let r = chipRect(t)
    let on = t in d.v.filter
    let col = tagColor(t)
    let rr = rect(r.l, r.t, r.r, r.b)
    c.fillRound(rr, 12, if on: rgb8(col) else: rgb8(col, 0.16))
    let label = $t & "  " & $d.v.countWith(t)
    c.drawText(label, d.fonts.chip, rr, if on: rgb8(0x0E1014'u32) else: rgb8(col))

proc paintCard(d: Drawer, k: int, now: int64) =
  let c = d.canvas
  let f = d.fonts
  let rel = d.v.all[d.v.shown[k]]
  let r = d.v.cardRect(k)
  let bg = if k == d.v.sel: CardSel elif k == d.v.hover: CardHover else: CardBg
  c.fillRound(rect(r.l, r.t, r.r, r.b), 8, rgb8(bg))
  if k == d.v.sel: c.strokeRect(rect(r.l + 0.5, r.t + 0.5, r.r - 0.5, r.b - 0.5), 1, rgb8(Accent, 0.6))
  c.fillRect(rect(r.l, r.t + 10, r.l + 4, r.b - 10), rgb8(primaryColor(rel.tags), if rel.seen: 0.4 else: 1.0))
  let x = r.l + 16
  let head = if rel.version.len > 0 and rel.version notin rel.title: rel.appName & "  " & rel.version else: rel.appName
  c.drawText(head, f.app, rect(x, r.t + 9, r.r - 86, r.t + 29), rgb8(TextHi))
  c.drawText(ageText(rel.published, now), f.small, rect(r.r - 86, r.t + 11, r.r - 12, r.t + 29), rgb8(TextLo))
  var cx = x
  for t in Tag:
    if t in rel.tags: cx += c.chip(f, cx, r.t + 33, $t, tagColor(t), true) + 5
  c.drawText(rel.title, f.title, rect(x, r.t + 57, r.r - 12, r.t + 77), rgb8(if rel.seen: TextLo else: TextHi))
  c.pushClip(rect(x, r.t + 80, r.r - 12, r.b - 6))
  c.drawText(preview(rel.body, 190), f.body, rect(x, r.t + 80, r.r - 12, r.b - 6), rgb8(TextLo))
  c.popClip()

proc paintList(d: Drawer) =
  let c = d.canvas
  let now = nowUnix()
  c.pushClip(rect(0, listTop(), DrawerW, listBottom()))
  for k in 0 ..< d.v.shown.len:
    let r = d.v.cardRect(k)
    if r.b < listTop() or r.t > listBottom(): continue
    d.paintCard(k, now)
  if d.v.shown.len == 0:
    let msg = if d.v.all.len == 0: "All caught up" else: "No release matches the filter"
    c.drawText(msg, d.fonts.title, rect(0, listTop() + 120, DrawerW, listTop() + 150), rgb8(TextLo))
  c.popClip()

proc paintDetail(d: Drawer) =
  let c = d.canvas
  let f = d.fonts
  let i = d.v.selected
  if i < 0: return
  let rel = d.v.all[i]
  let vp = detailViewport()
  let w = vp.r - vp.l
  c.pushClip(rect(vp.l, vp.t, vp.r, vp.b))
  var y = vp.t + 4 - d.v.detailScroll
  let head = rel.appName & (if rel.version.len > 0: "  ·  " & rel.version else: "")
  c.drawText(head, f.app, rect(vp.l, y, vp.r, y + 20), rgb8(TextLo))
  y += 26
  var tl = d.dw.textLayout(rel.title, f.detailTitle, w, 1000)
  c.drawLayout(vp.l, y, tl, rgb8(TextHi))
  y += tl.measure.h + 8
  comRelease(tl)
  var cx = vp.l
  for t in Tag:
    if t in rel.tags: cx += c.chip(f, cx, y, $t, tagColor(t), true) + 5
  let stamp = fromUnix(rel.published).local.format("yyyy-MM-dd HH:mm") & "  ·  " & ageText(rel.published, nowUnix())
  c.drawText(stamp, f.small, rect(vp.r - 200, y, vp.r, y + 18), rgb8(TextLo))
  y += 30
  c.fillRect(rect(vp.l, y, vp.r, y + 1), rgb8(Line))
  y += 10
  let text = if rel.body.len > 0: rel.body else: "(the feed carries no changelog text — use Open release)"
  var bl = d.dw.textLayout(text, f.body, w, 100000)
  c.drawLayout(vp.l, y, bl, rgb8(if rel.body.len > 0: TextHi else: TextLo))
  let total = (y + d.v.detailScroll - vp.t) + bl.measure.h + 12
  comRelease(bl)
  d.maxDetail = max(0, total - (vp.b - vp.t))
  c.popClip()
  let b = detailButtons()
  c.button(f, b[0], "Open (Enter)", true)
  c.button(f, b[1], "Diff (D)", false)
  c.button(f, b[2], "Seen (Space)", false)

proc paintFooter(d: Drawer) =
  let c = d.canvas
  c.fillRect(rect(0, listBottom(), DrawerW, DrawerH), rgb8(Bg))
  let hint = if d.v.mode == vmList: "↑↓ select   Enter open   → details   D diff   Space seen   A all   1–4 filter"
             else: "Enter open   D diff   Space mark seen   ← back   Esc"
  c.drawText(hint, d.fonts.hint, rect(Pad, listBottom() + 8, DrawerW - Pad, DrawerH), rgb8(TextLo))

proc qpcMs(since: int64): float =
  var now, freq: LARGE_INTEGER
  QueryPerformanceCounter(addr now)
  QueryPerformanceFrequency(addr freq)
  float(now.QuadPart - since) * 1000.0 / float(freq.QuadPart)

proc paint(d: Drawer) =
  trace("paint begin")
  let c = d.canvas
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  c.beginDraw()
  c.clear(rgb8(Bg))
  if d.v.mode == vmList:
    d.paintFilters()
    d.paintList()
  else:
    d.paintDetail()
  d.paintHeader()
  d.paintFooter()
  c.strokeRect(rect(0.5, 0.5, DrawerW - 0.5, DrawerH - 0.5), 1, rgb8(Line))   # the window has no frame or shadow
  let hr = c.endDraw()
  if hr == RecreateTarget:
    c.recreate()
    d.invalidate()
  d.lastPaintMs = qpcMs(t0)
  trace("paint end")
  if d.pendingOpen != 0:
    d.lastOpenMs = qpcMs(d.pendingOpen)
    d.pendingOpen = 0

# ---- window ---------------------------------------------------------------------------------------------

proc dispatch(d: Drawer, a: Action) =
  case a.kind
  of akNone: discard
  of akRedraw: d.invalidate()
  of akClose: ShowWindow(d.hwnd, SW_HIDE)
  else:
    if d.onAction != nil: d.onAction(a)
    d.invalidate()

proc isVisible*(d: Drawer): bool = IsWindowVisible(d.hwnd) != 0

proc hide*(d: Drawer) =
  if d.isVisible:
    ShowWindow(d.hwnd, SW_HIDE)
    d.hiddenAt = uint64(GetTickCount64())
    if d.onHidden != nil: d.onHidden()

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let d = inst
  if d == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(hwnd, addr ps)
    if d.canvas != nil and d.canvas.ready: d.paint()
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_ACTIVATE:
    if LOWORD(wParam) == WA_INACTIVE: d.hide()
    return 0
  of WM_KEYDOWN:
    d.dispatch(d.v.key(int(wParam)))
    return 0
  of WM_MOUSEMOVE:
    let k = d.v.hit(d.toDip(GET_X_LPARAM(lParam)), d.toDip(GET_Y_LPARAM(lParam)))
    let hover = if k.kind == hkCard and d.v.mode == vmList: k.index else: -1
    if hover != d.v.hover:
      d.v.hover = hover
      d.invalidate()
    return 0
  of WM_LBUTTONDOWN:
    let h = d.v.hit(d.toDip(GET_X_LPARAM(lParam)), d.toDip(GET_Y_LPARAM(lParam)))
    d.dispatch(d.v.click(h))
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(GET_WHEEL_DELTA_WPARAM(wParam)) / 120'f32
    d.v.scrollBy(-notches * 64)
    d.v.detailScroll = min(d.v.detailScroll, d.maxDetail)
    d.v.hover = -1
    d.invalidate()
    return 0
  of WM_DESTROY:
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc newDrawer*(onAction: proc (a: Action)): Drawer =
  ## Creates the hidden window and the Direct2D/DirectWrite resources. Raises GfxError if Direct2D is missing.
  result = Drawer(v: newView(), dpi: 96, onAction: onAction)
  inst = result
  let cls = newWideCString(ClassName)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = 0
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = cls
  discard RegisterClassExW(addr wc)
  result.hwnd = CreateWindowExW(WS_EX_TOOLWINDOW or WS_EX_TOPMOST, cls, newWideCString("ReleaseRadar"), WS_POPUP,
                                0, 0, 100, 100, 0, 0, wc.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  var corner = 2'i32                    # DWMWCP_ROUND (Windows 11; ignored elsewhere)
  discard dwmSetAttr(result.hwnd, 33, addr corner, 4)
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  result.canvas = newCanvas(cast[pointer](result.hwnd), 100, 100, 96)

proc setReleases*(d: Drawer, rels: seq[Release]) =
  d.v.setReleases(rels)
  if d.isVisible: d.invalidate()

proc show*(d: Drawer) =
  trace("show begin")
  ## Places the drawer in the bottom-right corner of the work area of the monitor under the cursor.
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr d.pendingOpen))
  var pt: POINT
  discard GetCursorPos(addr pt)
  let mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST)
  var mi: MONITORINFO
  mi.cbSize = DWORD(sizeof(MONITORINFO))
  discard GetMonitorInfoW(mon, addr mi)
  let wa = mi.rcWork
  let moved = mon != d.shownOn          # first show, or another monitor (maybe another DPI)
  if moved:
    # park the window on that monitor first: its DPI is only known once it lives there
    discard SetWindowPos(d.hwnd, HWND_TOPMOST, wa.right - 100, wa.bottom - 100, 100, 100, SWP_NOACTIVATE)
    d.dpi = max(getDpiForWindow(d.hwnd), 96'u32).float32
    d.shownOn = mon
  let dpi = d.dpi
  let w = int32(DrawerW * dpi / 96 + 0.5)
  let h = int32(DrawerH * dpi / 96 + 0.5)
  let margin = int32(12 * dpi / 96)
  if moved: d.canvas.resize(w.int, h.int, dpi)
  d.v.mode = vmList
  d.v.detailScroll = 0
  discard SetWindowPos(d.hwnd, HWND_TOPMOST, wa.right - w - margin, wa.bottom - h - margin, w, h, SWP_SHOWWINDOW)
  trace("SetWindowPos done")
  discard SetForegroundWindow(d.hwnd)
  trace("SetForegroundWindow done")
  d.invalidate()
  discard UpdateWindow(d.hwnd)
  trace("show end")

proc toggle*(d: Drawer) =
  ## Tray click / hotkey. A click on the tray icon deactivates (hides) the drawer just before this runs;
  ## treat that as "close" instead of reopening.
  if d.isVisible:
    d.hide()
  elif uint64(GetTickCount64()) - d.hiddenAt > 400:
    d.show()
  else:
    d.hiddenAt = 0

proc destroy*(d: Drawer) =
  d.canvas.destroy()
  DestroyWindow(d.hwnd)
