## A dialog window in the glass style of the programs' main windows: borderless rounded popup, blurred desktop behind a
## tinted surface, palette from the system theme. Dear ImGui (imguilite.nim) draws the widgets into the
## window's DirectComposition swapchain -- native Win32 controls cannot sit on such an alpha surface.
##
## The caller supplies a `draw` proc that runs once per frame and calls the imguilite widgets. Frames are
## drawn on demand (after input, while a text field is active), so an open dialog costs no CPU when idle.

import winim/lean
import winsys
import wingpu
import ./glass, ./palette, ./imguilite

const
  CornerRadius = 18'i32
  DialogTintAlpha = 0.93'f32     # more opaque than the main window: text fields and small print must stay readable
  TitleBarHeight = 44'i32
  CloseButtonWidth = 52'i32      # the right end of the title bar stays clickable (not a drag area)
  TitleButtonWidth = 32'i32      # each extra title-bar button left of the close button (see setTitleButtons)
  ResizeBorder = 6'i32           # resizable dialogs: this many pixels at each edge drag the size
  FramesAfterInput = 4           # ImGui needs a few frames to settle (hover, popups opening)
  CaretTimerMs = 250
  ClassName = "GlassUiDialog"

var glassFontPath* = r"C:\Windows\Fonts\segoeui.ttf"   ## the dialogs' font file; a program may point it at its own font

type
  GlassDialog* = ref object
    hwnd*: HWND
    owner: HWND
    blocksOwner: bool            # the owner is disabled while the dialog is open (modal)
    title: string
    width, height: int32
    fontScale: float32           # 1 = the usual 17 / 14.5 px fonts
    palette: GlassPalette
    gpu: Gpu
    bridge: Bridge
    ready: bool                  # GPU and ImGui are created lazily at the first paint
    framesLeft: int
    keepDrawing: bool            # a text field is active: keep drawing for the caret blink
    ticking*: bool               # the owner waits for something (e.g. a poll): draw every timer tick without input
    closing: bool
    closeOnDeactivate*: bool     # a menu-like popup: any click elsewhere closes it
    resizable: bool
    minWidth, minHeight: int32
    titleButtons: int32          # extra buttons left of the close button: their area is no drag area
    later: proc ()               # runs after the current frame is presented (slow actions)
    draw: proc (dialog: GlassDialog)
    onClosed: proc ()

var
  gDialogs: seq[GlassDialog]
  gDrawing: bool   # a frame is being built: ImGui contexts must never interleave
  glassKeyboardNav* = false   ## dialogs opened from now on: Tab / arrows reach every item, Space / Enter press it

proc dialogOf(hwnd: HWND): GlassDialog =
  for dialog in gDialogs:
    if dialog.hwnd == hwnd: return dialog

proc requestFrames*(dialog: GlassDialog, count = FramesAfterInput) =
  dialog.framesLeft = max(dialog.framesLeft, count)
  discard InvalidateRect(dialog.hwnd, nil, FALSE)

proc requestClose*(dialog: GlassDialog) = dialog.closing = true

proc size*(dialog: GlassDialog): tuple[width, height: int32] = (dialog.width, dialog.height)
  ## Current client size; changes when a resizable dialog is resized.

proc setTitleButtons*(dialog: GlassDialog, count: int) =
  ## Keeps room for `count` buttons left of the close button (drawn with imguilite.titleButton, slots 1..count):
  ## clicks there reach them instead of dragging the window.
  dialog.titleButtons = int32(count)

proc makeResizable*(dialog: GlassDialog, minWidth, minHeight: int32) =
  ## The edges and corners can be dragged to resize the dialog, down to the given size.
  dialog.resizable = true
  dialog.minWidth = minWidth; dialog.minHeight = minHeight
  # a popup window is only sized by the system with a sizing frame; WM_NCCALCSIZE keeps that frame invisible
  discard SetWindowLongPtrW(dialog.hwnd, GWL_STYLE, GetWindowLongPtrW(dialog.hwnd, GWL_STYLE) or WS_THICKFRAME)
  discard SetWindowPos(dialog.hwnd, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE or SWP_FRAMECHANGED)

proc runAfterFrame*(dialog: GlassDialog, action: proc ()) =
  ## Runs `action` once the current frame is on screen -- for actions that block (network), so that the
  ## status text set just before them is visible while they run. After `requestClose`: once the window is closed
  ## (for actions that open other windows: a dialog, a message box).
  dialog.later = action
  requestFrames(dialog)

proc closeNow(dialog: GlassDialog) =
  if dialog.blocksOwner: discard EnableWindow(dialog.owner, TRUE)   # before destroying: activation goes back to the owner
  discard DestroyWindow(dialog.hwnd)
  if dialog.owner != 0: discard SetForegroundWindow(dialog.owner)

proc renderFrame(dialog: GlassDialog) =
  if not dialog.ready:
    let colors = [rgbColor(dialog.palette.bg)]   # ImGui draws through D3D11; the D2D brush set is not used here
    if not initGpu(dialog.gpu, dialog.hwnd, dialog.width, dialog.height, colors):
      dialog.closing = true; return
    # nimqc:ignore(sink/cast) reason="winim's HWND is an int, the C++ bridge takes void*"
    dialog.bridge = createBridge(cast[pointer](dialog.hwnd), d3dDeviceOf(dialog.gpu),
                                 swapChainOf(dialog.gpu), glassFontPath, 17 * dialog.fontScale, 14.5 * dialog.fontScale)
    if pointer(dialog.bridge) == nil:
      releaseGpu(dialog.gpu); dialog.closing = true; return
    dialog.bridge.setNavKeyboard(glassKeyboardNav)
    let currentPalette = dialog.palette
    dialog.bridge.setStyle(currentPalette.bg, currentPalette.text, currentPalette.muted, currentPalette.accent, currentPalette.hot, currentPalette.dark, if currentPalette.flat: 1'f32 else: max(currentPalette.tintAlpha, DialogTintAlpha))
    if currentPalette.flat: dialog.bridge.setFlat()
    dialog.ready = true
  dialog.bridge.beginFrame(dialog.width, dialog.height)
  if titleBar(dialog.title) or escapePressed(): dialog.closing = true
  dialog.draw(dialog)
  dialog.keepDrawing = wantsFrames()
  dialog.bridge.endFrame(CornerRadius.float32)

proc isInput(msg: UINT): bool =
  (msg >= WM_MOUSEFIRST and msg <= WM_MOUSELAST) or (msg >= WM_KEYFIRST and msg <= WM_KEYLAST) or
    msg == WM_SETFOCUS or msg == WM_KILLFOCUS or msg == 0x02A3   # WM_MOUSELEAVE

proc takenByImGui(dialog: GlassDialog, hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): bool =
  if dialog == nil or not dialog.ready: return false
  # nimqc:ignore(sink/cast) reason="winim's HWND is an int, the C++ bridge takes void*"
  if dialog.bridge.handleMessage(cast[pointer](hwnd), uint32(msg), uint64(wParam), int64(lParam)): return true
  if isInput(msg): requestFrames(dialog)

# The window messages; `dialog` is nil while CreateWindowExW has not returned yet.

proc onPaint(dialog: GlassDialog, hwnd: HWND) =
  discard ValidateRect(hwnd, nil)
  if dialog == nil or dialog.closing: return
  if gDrawing:
    # A paint arriving while a frame is being built or presented (Present waits inside a COM call that
    # pumps messages). Don't invalidate again here -- that would spin the pump; the frame in progress
    # repaints the waiting dialogs when it is done.
    dialog.framesLeft = max(dialog.framesLeft, 1); return
  gDrawing = true
  renderFrame(dialog)
  gDrawing = false
  for other in gDialogs:
    if other != dialog and other.framesLeft > 0: discard InvalidateRect(other.hwnd, nil, FALSE)
  if dialog.closing:
    # requestClose + runAfterFrame: the action runs once the window is gone -- it may open other windows, which
    # take the focus (a closeOnDeactivate popup destroyed inside its own frame took ImGui down with it)
    let action = dialog.later
    dialog.later = nil
    closeNow(dialog)
    if action != nil: action()
  elif dialog.later != nil:
    let action = dialog.later
    dialog.later = nil
    action()
    if dialog.closing: closeNow(dialog)   # the action asked to close (OK after a blocking check): no later paint would do it
    else: requestFrames(dialog)
  elif dialog.framesLeft > 0:
    dec dialog.framesLeft
    discard InvalidateRect(hwnd, nil, FALSE)

proc onTimer(dialog: GlassDialog) =
  if dialog != nil and (dialog.keepDrawing or dialog.ticking): requestFrames(dialog, 1)

proc edgeSide(position, length: int32, corner: bool): int =
  ## Which of two opposite edges `position` grips: 0 the near one, 2 the far one, 1 neither.
  let reach = if corner: CornerRadius else: ResizeBorder
  if position < reach: 0
  elif position >= length - reach: 2
  else: 1

proc edgeAt(dialog: GlassDialog, point: POINT): LRESULT =
  ## The edge or corner a resizable dialog is gripped at, HTCLIENT if none.
  const Grips = [[HTTOPLEFT, HTTOP, HTTOPRIGHT], [HTLEFT, HTCLIENT, HTRIGHT], [HTBOTTOMLEFT, HTBOTTOM, HTBOTTOMRIGHT]]
  let dx = min(point.x, dialog.width - 1 - point.x)    # distance to the nearer side edge
  let dy = min(point.y, dialog.height - 1 - point.y)
  # the rounded corners are cut away by the window region: there a corner grip reaches CornerRadius along both edges
  let corner = dx < CornerRadius and dy < CornerRadius and min(dx, dy) < 2 * ResizeBorder
  LRESULT(Grips[edgeSide(point.y, dialog.height, corner)][edgeSide(point.x, dialog.width, corner)])

proc onHitTest(dialog: GlassDialog, hwnd: HWND, wParam: WPARAM, lParam: LPARAM): LRESULT =
  result = DefWindowProcW(hwnd, WM_NCHITTEST, wParam, lParam)
  if result != HTCLIENT or dialog == nil: return
  var point = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
  discard ScreenToClient(hwnd, addr point)
  if dialog.resizable: result = dialog.edgeAt(point)
  if result == HTCLIENT and point.y < TitleBarHeight and
     point.x < dialog.width - CloseButtonWidth - dialog.titleButtons * TitleButtonWidth:
    result = HTCAPTION   # drag by the title bar

proc onSize(dialog: GlassDialog, hwnd: HWND, wParam: WPARAM, lParam: LPARAM) =
  if dialog == nil or not dialog.resizable or wParam == SIZE_MINIMIZED: return
  let w = int32(LOWORD(lParam))
  let h = int32(HIWORD(lParam))
  if w > 0 and h > 0 and (w != dialog.width or h != dialog.height):
    dialog.width = w; dialog.height = h
    if not dialog.palette.flat: setRoundedRegion(hwnd, w, h, CornerRadius)
    # the bridge takes the new back buffer at the next frame; if resizing fails it keeps drawing at the old size
    if dialog.ready: discard resizeGpu(dialog.gpu, w, h)
    requestFrames(dialog)

proc onCalcSize(dialog: GlassDialog, hwnd: HWND, wParam: WPARAM, lParam: LPARAM): LRESULT =
  if dialog != nil and dialog.resizable and wParam != 0: return 0   # the client area is the whole window
  DefWindowProcW(hwnd, WM_NCCALCSIZE, wParam, lParam)

proc onMinMaxInfo(dialog: GlassDialog, lParam: LPARAM) =
  if dialog != nil and dialog.resizable:
    # nimqc:ignore(sink/cast) reason="WM_GETMINMAXINFO passes a MINMAXINFO pointer in lParam"
    let info = cast[ptr MINMAXINFO](lParam)
    info.ptMinTrackSize = POINT(x: dialog.minWidth, y: dialog.minHeight)

proc onActivate(dialog: GlassDialog, hwnd: HWND, wParam: WPARAM, lParam: LPARAM): LRESULT =
  if dialog != nil and dialog.closeOnDeactivate and LOWORD(wParam) == WA_INACTIVE:
    discard DestroyWindow(hwnd)   # no refocus of the owner: the window that took the focus keeps it
    return 0
  DefWindowProcW(hwnd, WM_ACTIVATE, wParam, lParam)   # gives the window the keyboard focus: without it no WM_CHAR reaches the text fields

proc onDestroy(dialog: GlassDialog, hwnd: HWND) =
  if dialog == nil: return
  discard KillTimer(hwnd, 1)
  if dialog.ready:
    destroy(dialog.bridge)   # ImGui's DX11 objects first, then the device they live on
    releaseGpu(dialog.gpu)
    dialog.ready = false
  let index = gDialogs.find(dialog)
  if index >= 0: gDialogs.delete(index)
  if dialog.onClosed != nil: dialog.onClosed()

proc glassProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let dialog = dialogOf(hwnd)
  if dialog.takenByImGui(hwnd, msg, wParam, lParam): return 1
  case msg
  of WM_PAINT: dialog.onPaint(hwnd)
  of WM_TIMER: dialog.onTimer()
  of WM_ERASEBKGND: result = 1
  of WM_NCHITTEST: result = dialog.onHitTest(hwnd, wParam, lParam)
  of WM_SIZE: dialog.onSize(hwnd, wParam, lParam)
  of WM_NCCALCSIZE: result = dialog.onCalcSize(hwnd, wParam, lParam)
  of WM_GETMINMAXINFO: dialog.onMinMaxInfo(lParam)
  of WM_ACTIVATE: result = dialog.onActivate(hwnd, wParam, lParam)
  of WM_CLOSE:
    if dialog != nil: closeNow(dialog)
  of WM_DESTROY: dialog.onDestroy(hwnd)
  else: result = DefWindowProcW(hwnd, msg, wParam, lParam)

# nimqc:ignore(param-count) reason="shared dialog API, callers name the optional parameters"
proc openGlassDialog*(owner: HWND, title: string, width, height, offsetY: int32, blocksOwner: bool,
                      draw: proc (dialog: GlassDialog), onClosed: proc () = nil,
                      atX = int32.low, atY = 0'i32, fontScale = 1.0'f32): GlassDialog =
  ## Opens the dialog centred horizontally on `owner`, `offsetY` below its top edge. `draw` runs for every
  ## frame. Closing (title-bar button, Escape) just destroys the window; the caller's OK / Cancel buttons
  ## call `requestClose` after doing their work. `fontScale` > 1: larger text (the caller sizes its layout to match).
  discard registerWindowClass(ClassName, glassProc)   # fails harmlessly when already registered

  result = GlassDialog(owner: owner, blocksOwner: blocksOwner, title: title, width: width, height: height, fontScale: fontScale,
                       palette: currentPalette(), draw: draw, onClosed: onClosed)
  gDialogs.add(result)
  var ownerRect: RECT
  # owner == 0: a main window -- centred on the primary monitor, with a taskbar button
  if owner == 0: ownerRect = RECT(left: 0, top: 0, right: GetSystemMetrics(SM_CXSCREEN), bottom: GetSystemMetrics(SM_CYSCREEN))
  else: discard GetWindowRect(owner, addr ownerRect)
  var x = ownerRect.left + ((ownerRect.right - ownerRect.left) - width) div 2
  var y = ownerRect.top + offsetY
  if atX != int32.low: x = atX; y = atY   # screen position given (popup menus)
  # keep the whole dialog on the owner's monitor (work area: without the taskbar)
  var area: RECT
  if workAreaOf(owner, area):
    x = max(area.left, min(x, area.right - width))
    y = max(area.top, min(y, area.bottom - height))
  result.hwnd = CreateWindowExW(DWORD(WS_EX_NOREDIRECTIONBITMAP) or (if owner == 0: DWORD(WS_EX_APPWINDOW) else: 0), ClassName, title, DWORD(WS_POPUP),
                                x, y, width, height, owner, 0, GetModuleHandleW(nil), nil)
  if not result.palette.flat:
    discard enableBlurBehind(result.hwnd)
    setRoundedRegion(result.hwnd, width, height, CornerRadius)
  if blocksOwner and owner != 0: discard EnableWindow(owner, FALSE)
  discard SetTimer(result.hwnd, 1, CaretTimerMs, nil)
  discard ShowWindow(result.hwnd, SW_SHOW)
  discard SetForegroundWindow(result.hwnd)
  requestFrames(result)
