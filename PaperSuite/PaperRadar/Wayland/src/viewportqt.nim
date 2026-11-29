## PaperRadar's main window on Wayland: the twin of ../../Windows/src/ui/viewport.nim (same API, so the program in
## ../../Windows/src/paperradar.nim runs on it) on a Qt window (../../../common/Wayland/src/qtwin.nim). It repaints
## only after input, a resize or new data. Key presses are handled as on Windows: the virtual key first (onKey),
## then the typed characters (onChar).
import std/unicode
import gfxqt/[com, d2d, dwrite, theme]
import qtwin, uipost
import types
import ui/[gridmodel, grid_renderer]

type
  Viewport* = ref object
    hwnd*: int                               ## the window number
    canvas: Canvas
    dw: DWrite
    fonts: GridFonts
    items*: seq[PaperItem]                   ## the loaded window of rows
    base*: int                               ## row number of items[0] in the filtered list
    state*: PaperGridState
    status*: string                          ## replaces the key hints in the status bar when set
    info*: string                            ## right of the hints: feed source, downloads, filter
    title*: string                           ## the window title last set
    onAction*: proc (v: Viewport, a: GridAction) {.closure.}
    onWindow*: proc (v: Viewport) {.closure.}   ## the visible rows are not (safely) inside `items`: reload them
    onMessage*: proc (msg: UINT, wParam: WPARAM, lParam: LPARAM): bool {.closure.}  ## host messages and timers
    onClosed*: proc () {.closure.}
    firstPaintMs*: float
    lastPaintMs*: float
    ins: InspectorView                       ## the slide-up drawer: selected paper, animation, scroll
    loadDetail*: proc (id: int64): PaperItem {.closure.}
    vaultNote*: proc (p: PaperItem): string {.closure.}
    themeMode*: ThemeMode                    ## what the user picked; auto follows the desktop

const
  TimerSlide = 4
  WindowMargin* = 60                         ## rows of reserve before a reload is requested

proc invalidate*(viewport: Viewport) = invalidate(viewport.hwnd)

proc setTitle*(viewport: Viewport, title: string) =
  viewport.title = title
  setTitle(viewport.hwnd, title)

proc applyTheme*(viewport: Viewport, mode: ThemeMode) =
  ## Light or dark palette (auto: whatever the desktop uses now) and a repaint.
  viewport.themeMode = mode
  setPalette(isDark(mode))
  viewport.invalidate()

proc canvasHeight(viewport: Viewport): float32 = viewport.canvas.heightDip

proc heightDip*(viewport: Viewport): float32 = viewport.state.gridHeight(viewport.canvasHeight)

proc rowsOnScreen*(viewport: Viewport): int = visibleRows(viewport.heightDip)

proc selectedPaper*(viewport: Viewport): int =
  let k = viewport.state.selectedRow - viewport.base
  if viewport.state.selectedRow >= 0 and k in 0 ..< viewport.items.len: k else: -1

proc syncDetail*(viewport: Viewport, force = false) =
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
  if viewport.onWindow == nil: return
  let state = viewport.state
  var first = state.scrollOffset
  var last = min(state.totalItems, state.scrollOffset + viewport.rowsOnScreen)
  if state.selectedRow >= 0:
    first = min(first, state.selectedRow)
    last = max(last, state.selectedRow + 1)
  if not windowCovers(viewport.base, viewport.items.len, state.totalItems, first, last, WindowMargin): viewport.onWindow(viewport)

proc setWindow*(viewport: Viewport, items: seq[PaperItem], base, total: int) =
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
  let target = if viewport.state.inspectorOpen: 1'f32 else: 0'f32
  if viewport.ins.slide != target: startTimer(viewport.hwnd, TimerSlide, 15)

proc paint(viewport: Viewport) =
  let canvas = viewport.canvas
  canvas.beginDraw()
  canvas.paintGrid(viewport.fonts, viewport.state, viewport.items, viewport.base, viewport.status, viewport.info, viewport.ins)
  discard canvas.endDraw()

proc dispatch*(viewport: Viewport, action: GridAction) =
  case action
  of gaNone: discard
  of gaClose: closeWin(viewport.hwnd)
  else:
    if action != gaRedraw:
      viewport.status = ""
      if viewport.onAction != nil: viewport.onAction(viewport, action)
    viewport.checkWindow()
    viewport.syncDetail()
    viewport.animate()
    viewport.invalidate()

proc onChar(viewport: Viewport, code: int) =
  ## One typed character, as WM_CHAR on Windows.
  if viewport.state.searching:
    if code >= 32 and code != 127: viewport.dispatch(viewport.state.typeText($Rune(code)))
    elif code == 8: viewport.dispatch(viewport.state.onChar('\b', viewport.heightDip))
    elif code == 0x13: viewport.dispatch(viewport.state.onChar('\x13', viewport.heightDip))   # Ctrl+S
  elif code < 128:
    viewport.dispatch(viewport.state.onChar(char(code), viewport.heightDip))

proc handle(viewport: Viewport, event: WinEvent) =
  case event.kind
  of EvPaint:
    if viewport.canvas.ready: viewport.paint()
  of EvResize:
    viewport.canvas.resize(int(event.x), int(event.y), 96)
    viewport.state.ensureVisible(viewport.heightDip)
    viewport.checkWindow()
    viewport.invalidate()
  of EvTheme:
    if viewport.themeMode == tmAuto: viewport.applyTheme(tmAuto)
  of EvPost:
    if viewport.onMessage != nil: discard viewport.onMessage(UINT(event.a), 0, 0)
  of EvTimer:
    if event.a == TimerSlide:
      let target = if viewport.state.inspectorOpen: 1'f32 else: 0'f32
      const step = 0.14'f32                          # ~7 ticks of 15 ms: the drawer is there in about 100 ms
      if viewport.ins.slide < target: viewport.ins.slide = min(target, viewport.ins.slide + step)
      else: viewport.ins.slide = max(target, viewport.ins.slide - step)
      if viewport.ins.slide == target: stopTimer(viewport.hwnd, TimerSlide)
      viewport.invalidate()
    elif viewport.onMessage != nil:
      discard viewport.onMessage(UINT(WM_TIMER), WPARAM(event.a), 0)
  of EvKey:
    # Windows: WM_KEYDOWN, then WM_CHAR; a key that closes the help must not also act
    let helpWasOpen = viewport.state.helpOpen
    if event.a != 0: viewport.dispatch(viewport.state.onKey(event.a, viewport.heightDip))
    if helpWasOpen: return
    for rune in event.text.runes: viewport.onChar(rune.int)
  of EvWheel:
    if viewport.state.helpOpen: return
    let notches = int(event.y)
    let overDrawer = viewport.state.inspectorOpen and
      event.b.float32 >= inspectorTop(viewport.canvasHeight, viewport.ins.slide)
    if overDrawer:                                  # the wheel scrolls the abstract, not the grid
      viewport.ins.scrollY = clamp(viewport.ins.scrollY - notches.float32 * 40, 0,
                                   max(0'f32, viewport.ins.contentH - viewport.ins.bodyH))
      viewport.invalidate()
      return
    viewport.state.scrollBy(-notches * WheelRows, viewport.heightDip)
    viewport.checkWindow()
    viewport.invalidate()
  of EvMouseDown, EvMouseDouble:
    if viewport.state.helpOpen:
      viewport.state.helpOpen = false
      viewport.invalidate()
      return
    let row = viewport.state.rowAt(event.y, viewport.heightDip)
    if row >= 0:
      viewport.state.selectedRow = row
      if event.kind == EvMouseDouble: viewport.dispatch(gaOpenPdf)
      else:
        viewport.syncDetail()
        viewport.invalidate()
  of EvClose:
    if viewport.onClosed != nil: viewport.onClosed()
  else: discard

proc newViewport*(onAction: proc (viewport: Viewport, action: GridAction)): Viewport =
  ## Creates the (hidden) window and the drawing resources.
  let viewport = Viewport(onAction: onAction, state: newGridState())
  viewport.hwnd = createWin("PaperRadar", 1280, 800, 640, 400, proc (event: WinEvent) = viewport.handle(event))
  viewport.dw = newDWrite()
  viewport.fonts = makeFonts(viewport.dw)
  viewport.canvas = newCanvas(cast[pointer](viewport.hwnd), int(winWidth(viewport.hwnd)), int(winHeight(viewport.hwnd)), 96)
  viewport

proc show*(viewport: Viewport, maximized = true) = showWin(viewport.hwnd, maximized)

proc press*(viewport: Viewport, character: char) =
  ## Feeds a typed character to the grid (self test): the same path as a real key press.
  if viewport.state.searching: viewport.dispatch(viewport.state.typeText($character))
  else: viewport.dispatch(viewport.state.onChar(character, viewport.heightDip))

proc destroy*(viewport: Viewport) = viewport.canvas.destroy()

proc pressKey*(viewport: Viewport, virtualKey: int) =
  viewport.dispatch(viewport.state.onKey(virtualKey, viewport.heightDip))

proc sendKey*(viewport: Viewport, virtualKey: int, text: string) =
  ## A real key press as the window gets it (self test): virtual key, then its characters.
  viewport.handle(WinEvent(kind: EvKey, a: virtualKey, text: text))

proc detail*(viewport: Viewport): PaperItem = viewport.ins.detail
proc slideProgress*(viewport: Viewport): float32 = viewport.ins.slide
