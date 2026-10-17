## The main window: a resizable top-level window with a Direct2D render target. It repaints only after input,
## a resize or new data, so it costs no CPU while idle.
##
## The grid shows rows [base, base + items.len) of `state.totalItems` filtered papers: the program loads a window
## of rows from the repository and is asked (`onWindow`) for another one when the visible rows come near its edge.
import std/unicode
import winim/lean
import gfx/[com, d2d, dwrite, theme]
import types
import gridmodel, grid_renderer

type
  Viewport* = ref object
    hwnd*: HWND
    canvas: Canvas
    dw: DWrite
    fonts: GridFonts
    dpi: float32
    items*: seq[PaperItem]                   ## the loaded window of rows
    base*: int                               ## row number of items[0] in the filtered list
    state*: PaperGridState
    status*: string                          ## replaces the key hints in the status bar when set
    info*: string                            ## right of the hints: feed source, downloads, filter
    onAction*: proc (v: Viewport, a: GridAction) {.closure.}
    onWindow*: proc (v: Viewport) {.closure.}   ## the visible rows are not (safely) inside `items`: reload them
    onMessage*: proc (msg: UINT, wParam: WPARAM, lParam: LPARAM): bool {.closure.}  ## WM_APP+ and timers; true = handled
    firstPaintMs*: float                     ## show -> first frame presented
    lastPaintMs*: float
    pendingShow: int64                       ## QueryPerformanceCounter at show, 0 = not measuring
    skipChar: bool                           ## the next WM_CHAR belongs to a key that already closed the help
    ins: InspectorView                       ## the slide-up drawer: selected paper, animation, scroll
    loadDetail*: proc (id: int64): PaperItem {.closure.}       ## abstract + gist of one paper
    vaultNote*: proc (p: PaperItem): string {.closure.}        ## "in vault: ..." line of the drawer
    themeMode*: ThemeMode                    ## what the user picked; auto follows Windows

const
  ClassName = "PaperRadarMain"
  WmDpiChanged = 0x02E0
  TimerTrim = 1
  TimerSlide = 4
  WindowMargin* = 60                         ## rows of reserve before a reload is requested

var inst: Viewport

proc emptyWorkingSet(process: HANDLE): BOOL {.stdcall, dynlib: "kernel32", importc: "K32EmptyWorkingSet".}
proc getDpiForWindow(h: HWND): uint32 {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}

proc qpcMs(since: int64): float =
  var now, freq: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr now))
  QueryPerformanceFrequency(cast[ptr LARGE_INTEGER](addr freq))
  (now - since).float * 1000.0 / freq.float

proc invalidate*(v: Viewport) = discard InvalidateRect(v.hwnd, nil, FALSE)

proc applyTheme*(v: Viewport, mode: ThemeMode) =
  ## Light or dark palette (auto: whatever Windows uses now), title bar and a repaint.
  v.themeMode = mode
  setPalette(isDark(mode))
  titleBar(v.hwnd, paletteDark, pal.headBgCol, pal.textHiCol)
  v.invalidate()


proc canvasHeight(v: Viewport): float32 = v.canvas.heightDip

proc heightDip*(v: Viewport): float32 =
  ## The height the grid rows may use (what the model wants): the window minus the inspector while it is open.
  v.state.gridHeight(v.canvasHeight)

proc rowsOnScreen*(v: Viewport): int = visibleRows(v.heightDip)

proc selectedPaper*(v: Viewport): int =
  ## Index into `items` of the selected row, -1 if none or not loaded.
  let k = v.state.selectedRow - v.base
  if v.state.selectedRow >= 0 and k in 0 ..< v.items.len: k else: -1

proc syncDetail*(v: Viewport, force = false) =
  ## While the inspector is open it shows the selected paper: loads abstract and gist when the selection changed
  ## (`force` after something about the same paper changed, e.g. its PDF arrived).
  if not v.state.inspectorOpen: return
  let k = v.selectedPaper
  if k < 0:
    v.ins.detail = PaperItem()
    return
  let id = v.items[k].id
  if (force or id != v.ins.detail.id) and v.loadDetail != nil:
    if id != v.ins.detail.id: v.ins.scrollY = 0
    v.ins.detail = v.loadDetail(id)
    v.ins.vaultNote = if v.vaultNote != nil: v.vaultNote(v.ins.detail) else: ""

proc checkWindow(v: Viewport) =
  ## Asks for other rows when the visible ones, or the selected one, are too close to the edge of the loaded window.
  if v.onWindow == nil: return
  let s = v.state
  var first = s.scrollOffset
  var last = min(s.totalItems, s.scrollOffset + v.rowsOnScreen)
  if s.selectedRow >= 0:
    first = min(first, s.selectedRow)
    last = max(last, s.selectedRow + 1)
  if not windowCovers(v.base, v.items.len, s.totalItems, first, last, WindowMargin): v.onWindow(v)

proc setWindow*(v: Viewport, items: seq[PaperItem], base, total: int) =
  ## New rows [base, base + items.len) of a list of `total`; keeps selection and scroll position inside the list.
  v.items = items
  v.base = base
  v.state.totalItems = total
  if total == 0: v.state.selectedRow = -1
  elif v.state.selectedRow >= total: v.state.selectedRow = total - 1
  elif v.state.selectedRow < 0: v.state.selectedRow = 0
  v.state.ensureVisible(v.heightDip)
  v.syncDetail()
  v.invalidate()

proc animate(v: Viewport) =
  ## Starts the slide timer if the drawer is not where it should be; it stops itself on arrival.
  let target = if v.state.inspectorOpen: 1'f32 else: 0'f32
  if v.ins.slide != target: discard SetTimer(v.hwnd, TimerSlide, 15, nil)

proc paint(v: Viewport) =
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  let c = v.canvas
  c.beginDraw()
  c.paintGrid(v.fonts, v.state, v.items, v.base, v.status, v.info, v.ins)
  if c.endDraw() == RecreateTarget:
    c.recreate()
    v.invalidate()
  v.lastPaintMs = qpcMs(t0)
  if v.pendingShow != 0:
    v.firstPaintMs = qpcMs(v.pendingShow)
    v.pendingShow = 0

proc dispatch*(v: Viewport, a: GridAction) =
  case a
  of gaNone: discard
  of gaClose: DestroyWindow(v.hwnd)
  else:
    if a != gaRedraw:
      v.status = ""
      if v.onAction != nil: v.onAction(v, a)
    v.checkWindow()
    v.syncDetail()
    v.animate()
    v.invalidate()

proc resizeTarget(v: Viewport) =
  var r: RECT
  discard GetClientRect(v.hwnd, addr r)
  v.canvas.resize(r.right.int, r.bottom.int, v.dpi)
  v.state.ensureVisible(v.heightDip)
  v.checkWindow()

proc typedText(wParam: WPARAM): string =
  ## A WM_CHAR code unit as UTF-8 ("" for control characters and lone surrogates).
  let cp = int(wParam)
  if cp < 32 or cp == 127 or cp in 0xD800 .. 0xDFFF: "" else: $Rune(cp)

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let v = inst
  if v == nil or v.canvas == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  if (msg >= WM_APP or (msg == WM_TIMER and wParam != TimerTrim and wParam != TimerSlide)) and v.onMessage != nil:
    if v.onMessage(msg, wParam, lParam): return 0
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(hwnd, addr ps)
    if v.canvas.ready: v.paint()
    discard EndPaint(hwnd, addr ps)
    discard SetTimer(hwnd, TimerTrim, 3000, nil)   # idle footprint: give the pages back 3 s after the last frame
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SETTINGCHANGE:
    if v.themeMode == tmAuto and isThemeChange(lParam): v.applyTheme(tmAuto)   # Windows switched its app colours
    return 0
  of WM_TIMER:
    if wParam == TimerTrim:
      discard KillTimer(hwnd, TimerTrim)
      discard emptyWorkingSet(GetCurrentProcess())
    elif wParam == TimerSlide:
      let target = if v.state.inspectorOpen: 1'f32 else: 0'f32
      let step = 0.14'f32                          # ~7 ticks of 15 ms: the drawer is there in about 100 ms
      if v.ins.slide < target: v.ins.slide = min(target, v.ins.slide + step)
      else: v.ins.slide = max(target, v.ins.slide - step)
      if v.ins.slide == target: discard KillTimer(hwnd, TimerSlide)
      v.invalidate()
    return 0
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      v.resizeTarget()
      v.invalidate()
    return 0
  of WmDpiChanged:
    v.dpi = float32(HIWORD(wParam))
    let r = cast[ptr RECT](lParam)
    discard SetWindowPos(hwnd, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    v.resizeTarget()
    return 0
  of WM_CHAR:
    if v.skipChar:
      v.skipChar = false
      return 0
    if v.state.searching:
      let t = typedText(wParam)
      if t.len > 0: v.dispatch(v.state.typeText(t))
      elif wParam == 8: v.dispatch(v.state.onChar('\b', v.heightDip))
      elif wParam == 0x13: v.dispatch(v.state.onChar('\x13', v.heightDip))   # Ctrl+S
    elif wParam < 128:
      v.dispatch(v.state.onChar(char(wParam), v.heightDip))
    return 0
  of WM_KEYDOWN:
    v.skipChar = false                             # a stale flag from a key without a character (arrows)
    let helpWasOpen = v.state.helpOpen
    v.dispatch(v.state.onKey(int(wParam), v.heightDip))
    if helpWasOpen: v.skipChar = true              # the key that closed the help must not also act: swallow its WM_CHAR
    return 0
  of WM_MOUSEWHEEL:
    if v.state.helpOpen: return 0
    let notches = GET_WHEEL_DELTA_WPARAM(wParam) div 120
    var pt = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))     # wheel coordinates are screen coordinates
    discard ScreenToClient(hwnd, addr pt)
    let overDrawer = v.state.inspectorOpen and
      float32(pt.y) * 96'f32 / v.dpi >= inspectorTop(v.canvasHeight, v.ins.slide)
    if overDrawer:                                  # the wheel scrolls the abstract, not the grid
      v.ins.scrollY = clamp(v.ins.scrollY - notches.float32 * 40, 0, max(0'f32, v.ins.contentH - v.ins.bodyH))
    else:
      v.state.scrollBy(-notches * WheelRows, v.heightDip)
      v.checkWindow()
    v.invalidate()
    return 0
  of WM_LBUTTONDOWN:
    if v.state.helpOpen:                           # a click closes the help
      v.state.helpOpen = false
      v.invalidate()
      return 0
    let y = float32(GET_Y_LPARAM(lParam)) * 96'f32 / v.dpi
    let row = v.state.rowAt(y, v.heightDip)
    if row >= 0:
      v.state.selectedRow = row
      v.syncDetail()
      v.invalidate()
    return 0
  of WM_LBUTTONDBLCLK:
    if v.state.helpOpen:
      v.state.helpOpen = false
      v.invalidate()
      return 0
    let y = float32(GET_Y_LPARAM(lParam)) * 96'f32 / v.dpi
    let row = v.state.rowAt(y, v.heightDip)
    if row >= 0:
      v.state.selectedRow = row
      v.dispatch(gaOpenPdf)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc newViewport*(onAction: proc (v: Viewport, a: GridAction)): Viewport =
  ## Creates the (hidden) window and the Direct2D/DirectWrite resources. Raises GfxError if Direct2D is missing.
  result = Viewport(dpi: 96, onAction: onAction, state: newGridState())
  inst = result
  let cls = newWideCString(ClassName)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = cls
  discard RegisterClassExW(addr wc)
  result.hwnd = CreateWindowExW(0, cls, newWideCString("PaperRadar"), WS_OVERLAPPEDWINDOW,
                                CW_USEDEFAULT, CW_USEDEFAULT, 1280, 800, 0, 0, wc.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  result.dpi = max(getDpiForWindow(result.hwnd), 96'u32).float32
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  var r: RECT
  discard GetClientRect(result.hwnd, addr r)
  result.canvas = newCanvas(cast[pointer](result.hwnd), r.right.int, r.bottom.int, result.dpi)

proc show*(v: Viewport, maximized = true) =
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr v.pendingShow))
  discard ShowWindow(v.hwnd, if maximized: SW_SHOWMAXIMIZED else: SW_SHOWNORMAL)
  discard UpdateWindow(v.hwnd)

proc press*(v: Viewport, c: char) =
  ## Feeds a typed character to the grid (self test): the same path as a real key press.
  if v.state.searching: v.dispatch(v.state.typeText($c)) else: v.dispatch(v.state.onChar(c, v.heightDip))

proc destroy*(v: Viewport) =
  v.canvas.destroy()

proc pressKey*(v: Viewport, vk: int) =
  ## Feeds a virtual key to the grid (self test).
  v.dispatch(v.state.onKey(vk, v.heightDip))

proc detail*(v: Viewport): PaperItem = v.ins.detail
proc slideProgress*(v: Viewport): float32 = v.ins.slide
