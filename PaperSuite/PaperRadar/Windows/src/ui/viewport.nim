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

proc invalidate*(viewport: Viewport) = discard InvalidateRect(viewport.hwnd, nil, FALSE)

proc setTitle*(viewport: Viewport, title: string) = discard SetWindowTextW(viewport.hwnd, title)

proc applyTheme*(viewport: Viewport, mode: ThemeMode) =
  ## Light or dark palette (auto: whatever Windows uses now), title bar and a repaint.
  viewport.themeMode = mode
  setPalette(isDark(mode))
  titleBar(viewport.hwnd, paletteDark, pal.headBgCol, pal.textHiCol)
  viewport.invalidate()


proc canvasHeight(viewport: Viewport): float32 = viewport.canvas.heightDip

proc heightDip*(viewport: Viewport): float32 =
  ## The height the grid rows may use (what the model wants): the window minus the inspector while it is open.
  viewport.state.gridHeight(viewport.canvasHeight)

proc rowsOnScreen*(viewport: Viewport): int = visibleRows(viewport.heightDip)

proc selectedPaper*(viewport: Viewport): int =
  ## Index into `items` of the selected row, -1 if none or not loaded.
  let k = viewport.state.selectedRow - viewport.base
  if viewport.state.selectedRow >= 0 and k in 0 ..< viewport.items.len: k else: -1

proc syncDetail*(viewport: Viewport, force = false) =
  ## While the inspector is open it shows the selected paper: loads abstract and gist when the selection changed
  ## (`force` after something about the same paper changed, e.g. its PDF arrived).
  if not viewport.state.inspectorOpen: return
  let k = viewport.selectedPaper
  if k < 0:
    viewport.ins.detail = PaperItem()
    return
  let id = viewport.items[k].id
  if (force or id != viewport.ins.detail.id) and viewport.loadDetail != nil:
    if id != viewport.ins.detail.id: viewport.ins.scrollY = 0
    viewport.ins.detail = viewport.loadDetail(id)
    viewport.ins.vaultNote = if viewport.vaultNote != nil: viewport.vaultNote(viewport.ins.detail) else: ""

proc checkWindow(viewport: Viewport) =
  ## Asks for other rows when the visible ones, or the selected one, are too close to the edge of the loaded window.
  if viewport.onWindow == nil: return
  let state = viewport.state
  var first = state.scrollOffset
  var last = min(state.totalItems, state.scrollOffset + viewport.rowsOnScreen)
  if state.selectedRow >= 0:
    first = min(first, state.selectedRow)
    last = max(last, state.selectedRow + 1)
  if not windowCovers(viewport.base, viewport.items.len, state.totalItems, first, last, WindowMargin): viewport.onWindow(viewport)

proc setWindow*(viewport: Viewport, items: seq[PaperItem], base, total: int) =
  ## New rows [base, base + items.len) of a list of `total`; keeps selection and scroll position inside the list.
  viewport.items = items
  viewport.base = base
  viewport.state.totalItems = total
  if total == 0: viewport.state.selectedRow = -1
  elif viewport.state.selectedRow >= total: viewport.state.selectedRow = total - 1
  elif viewport.state.selectedRow < 0: viewport.state.selectedRow = 0
  viewport.state.ensureVisible(viewport.heightDip)
  viewport.syncDetail()
  viewport.invalidate()

proc animate(viewport: Viewport) =
  ## Starts the slide timer if the drawer is not where it should be; it stops itself on arrival.
  let target = if viewport.state.inspectorOpen: 1'f32 else: 0'f32
  if viewport.ins.slide != target: discard SetTimer(viewport.hwnd, TimerSlide, 15, nil)

proc paint(viewport: Viewport) =
  var t0: int64
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr t0))
  let canvas = viewport.canvas
  canvas.beginDraw()
  canvas.paintGrid(viewport.fonts, viewport.state, viewport.items, viewport.base, viewport.status, viewport.info, viewport.ins)
  if canvas.endDraw() == RecreateTarget:
    canvas.recreate()
    viewport.invalidate()
  viewport.lastPaintMs = qpcMs(t0)
  if viewport.pendingShow != 0:
    viewport.firstPaintMs = qpcMs(viewport.pendingShow)
    viewport.pendingShow = 0

proc dispatch*(viewport: Viewport, action: GridAction) =
  case action
  of gaNone: discard
  of gaClose: DestroyWindow(viewport.hwnd)
  else:
    if action != gaRedraw:
      viewport.status = ""
      if viewport.onAction != nil: viewport.onAction(viewport, action)
    viewport.checkWindow()
    viewport.syncDetail()
    viewport.animate()
    viewport.invalidate()

proc resizeTarget(viewport: Viewport) =
  var rect: RECT
  discard GetClientRect(viewport.hwnd, addr rect)
  viewport.canvas.resize(rect.right.int, rect.bottom.int, viewport.dpi)
  viewport.state.ensureVisible(viewport.heightDip)
  viewport.checkWindow()

proc typedText(wParam: WPARAM): string =
  ## A WM_CHAR code unit as UTF-8 ("" for control characters and lone surrogates).
  let codepoint = int(wParam)
  if codepoint < 32 or codepoint == 127 or codepoint in 0xD800 .. 0xDFFF: "" else: $Rune(codepoint)

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let viewport = inst
  if viewport == nil or viewport.canvas == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  if (msg >= WM_APP or (msg == WM_TIMER and wParam != TimerTrim and wParam != TimerSlide)) and viewport.onMessage != nil:
    if viewport.onMessage(msg, wParam, lParam): return 0
  case msg
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(hwnd, addr paintStruct)
    if viewport.canvas.ready: viewport.paint()
    discard EndPaint(hwnd, addr paintStruct)
    discard SetTimer(hwnd, TimerTrim, 3000, nil)   # idle footprint: give the pages back 3 s after the last frame
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SETTINGCHANGE:
    if viewport.themeMode == tmAuto and isThemeChange(lParam): viewport.applyTheme(tmAuto)   # Windows switched its app colours
    return 0
  of WM_TIMER:
    if wParam == TimerTrim:
      discard KillTimer(hwnd, TimerTrim)
      discard emptyWorkingSet(GetCurrentProcess())
    elif wParam == TimerSlide:
      let target = if viewport.state.inspectorOpen: 1'f32 else: 0'f32
      const step = 0.14'f32                          # ~7 ticks of 15 ms: the drawer is there in about 100 ms
      if viewport.ins.slide < target: viewport.ins.slide = min(target, viewport.ins.slide + step)
      else: viewport.ins.slide = max(target, viewport.ins.slide - step)
      if viewport.ins.slide == target: discard KillTimer(hwnd, TimerSlide)
      viewport.invalidate()
    return 0
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      viewport.resizeTarget()
      viewport.invalidate()
    return 0
  of WmDpiChanged:
    viewport.dpi = float32(HIWORD(wParam))
    let rect = cast[ptr RECT](lParam)
    discard SetWindowPos(hwnd, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    viewport.resizeTarget()
    return 0
  of WM_CHAR:
    if viewport.skipChar:
      viewport.skipChar = false
      return 0
    if viewport.state.searching:
      let text = typedText(wParam)
      if text.len > 0: viewport.dispatch(viewport.state.typeText(text))
      elif wParam == 8: viewport.dispatch(viewport.state.onChar('\b', viewport.heightDip))
      elif wParam == 0x13: viewport.dispatch(viewport.state.onChar('\x13', viewport.heightDip))   # Ctrl+S
    elif wParam < 128:
      viewport.dispatch(viewport.state.onChar(char(wParam), viewport.heightDip))
    return 0
  of WM_KEYDOWN:
    viewport.skipChar = false                             # a stale flag from a key without a character (arrows)
    let helpWasOpen = viewport.state.helpOpen
    viewport.dispatch(viewport.state.onKey(int(wParam), viewport.heightDip))
    if helpWasOpen: viewport.skipChar = true              # the key that closed the help must not also act: swallow its WM_CHAR
    return 0
  of WM_MOUSEWHEEL:
    if viewport.state.helpOpen: return 0
    let notches = GET_WHEEL_DELTA_WPARAM(wParam) div 120
    var point = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))     # wheel coordinates are screen coordinates
    discard ScreenToClient(hwnd, addr point)
    let overDrawer = viewport.state.inspectorOpen and
      float32(point.y) * 96'f32 / viewport.dpi >= inspectorTop(viewport.canvasHeight, viewport.ins.slide)
    if overDrawer:                                  # the wheel scrolls the abstract, not the grid
      viewport.ins.scrollY = clamp(viewport.ins.scrollY - notches.float32 * 40, 0, max(0'f32, viewport.ins.contentH - viewport.ins.bodyH))
    else:
      viewport.state.scrollBy(-notches * WheelRows, viewport.heightDip)
      viewport.checkWindow()
    viewport.invalidate()
    return 0
  of WM_LBUTTONDOWN:
    if viewport.state.helpOpen:                           # a click closes the help
      viewport.state.helpOpen = false
      viewport.invalidate()
      return 0
    let y = float32(GET_Y_LPARAM(lParam)) * 96'f32 / viewport.dpi
    let row = viewport.state.rowAt(y, viewport.heightDip)
    if row >= 0:
      viewport.state.selectedRow = row
      viewport.syncDetail()
      viewport.invalidate()
    return 0
  of WM_LBUTTONDBLCLK:
    if viewport.state.helpOpen:
      viewport.state.helpOpen = false
      viewport.invalidate()
      return 0
    let y = float32(GET_Y_LPARAM(lParam)) * 96'f32 / viewport.dpi
    let row = viewport.state.rowAt(y, viewport.heightDip)
    if row >= 0:
      viewport.state.selectedRow = row
      viewport.dispatch(gaOpenPdf)
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc newViewport*(onAction: proc (viewport: Viewport, action: GridAction)): Viewport =
  ## Creates the (hidden) window and the Direct2D/DirectWrite resources. Raises GfxError if Direct2D is missing.
  result = Viewport(dpi: 96, onAction: onAction, state: newGridState())
  inst = result
  let cls = newWideCString(ClassName)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = cls
  discard RegisterClassExW(addr windowClass)
  result.hwnd = CreateWindowExW(0, cls, newWideCString("PaperRadar"), WS_OVERLAPPEDWINDOW,
                                CW_USEDEFAULT, CW_USEDEFAULT, 1280, 800, 0, 0, windowClass.hInstance, nil)
  if result.hwnd == 0: raise newException(GfxError, "CreateWindowEx failed")
  result.dpi = max(getDpiForWindow(result.hwnd), 96'u32).float32
  result.dw = newDWrite()
  result.fonts = makeFonts(result.dw)
  var rect: RECT
  discard GetClientRect(result.hwnd, addr rect)
  result.canvas = newCanvas(cast[pointer](result.hwnd), rect.right.int, rect.bottom.int, result.dpi)

proc show*(viewport: Viewport, maximized = true) =
  QueryPerformanceCounter(cast[ptr LARGE_INTEGER](addr viewport.pendingShow))
  discard ShowWindow(viewport.hwnd, if maximized: SW_SHOWMAXIMIZED else: SW_SHOWNORMAL)
  discard UpdateWindow(viewport.hwnd)

proc press*(viewport: Viewport, character: char) =
  ## Feeds a typed character to the grid (self test): the same path as a real key press.
  if viewport.state.searching: viewport.dispatch(viewport.state.typeText($character)) else: viewport.dispatch(viewport.state.onChar(character, viewport.heightDip))

proc destroy*(viewport: Viewport) =
  viewport.canvas.destroy()

proc pressKey*(viewport: Viewport, virtualKey: int) =
  ## Feeds a virtual key to the grid (self test).
  viewport.dispatch(viewport.state.onKey(virtualKey, viewport.heightDip))

proc detail*(viewport: Viewport): PaperItem = viewport.ins.detail
proc slideProgress*(viewport: Viewport): float32 = viewport.ins.slide
