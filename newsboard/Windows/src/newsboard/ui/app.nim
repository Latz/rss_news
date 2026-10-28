## The Newsboard window on Windows: a frameless Win32 popup composited with Direct2D / DirectWrite.
## Almost nothing animates, so there is no render thread: a frame is drawn on WM_PAINT only (hover, tab change,
## new data, resize all just invalidate the window). The one animation, the fade-in after a tab switch, runs on a
## 16 ms timer for 320 ms and then stops. What the window shows and how it reacts is the shared
## board view (common/ui/boardview.nim); this file is the window, its timers and the mouse plumbing.

import winim/lean
import winim/shell
import winsys
import model, config, i18n, platform
import glassui/glass
import ./[gpu, palette, canvas_d2d]
import ui/boardview
export boardview

const
  WM_AIDONE*    = WM_APP + ord(ueAiDone)
  WM_EMBEDDONE* = WM_APP + ord(ueEmbedDone)
  WM_IMAGEDONE* = WM_APP + ord(ueImageDone)
  WM_TOPICSDONE* = WM_APP + ord(ueTopicsDone)
  WM_FEEDLINK*  = WM_APP + ord(ueFeedLink)   # feedlink thread: the feed source has news (mode, status, articles in the DB)
  TimerTick     = 1
  TimerTip      = 2
  TimerSkeleton = 3
  TimerHold     = 4
  TimerFade     = 5
  TimerRowAnim  = 6
  HoldMs        = 500      # a press held this long (without moving) turns into a window drag
  HoldSlop      = 4        # pixels the pointer may wander during that time
  MenuBase      = 1000
  ClassName = "NewsboardWindow"

type
  WinWindow = object
    hwnd: HWND
    canvas: WinCanvas
    tracking: bool
    dragMoved: bool           # the window really moved during the drag (a long press without movement still counts as a click)
    pressing, dragging: bool  # left button down (waiting for the long press) / long press turned into a window drag
    pressScreen: POINT        # screen position of the press
    dragOrigin: POINT         # window top-left at the start of the drag
    wheelAcc: int             # Ctrl + wheel: delta not yet worth a notch (precision wheels send small steps)

var gWin: WinWindow

template gApp*: untyped = gBoard   ## the board state newsboard.nim talks to

proc windowHandle*(): HWND = gWin.hwnd

proc xOf(lParam: LPARAM): float32 = cast[int16](uint16(lParam and 0xFFFF)).float32   # signed: negative on a monitor left of the primary
proc yOf(lParam: LPARAM): float32 = cast[int16](uint16((lParam shr 16) and 0xFFFF)).float32

proc pumpFrame*() =
  ## Draws one frame right now. The start-up code calls it between its blocking load steps so the
  ## placeholder animation keeps moving although the message loop is not running yet.
  if gWin.hwnd != 0:
    discard InvalidateRect(gWin.hwnd, nil, FALSE)
    discard UpdateWindow(gWin.hwnd)

proc setAlwaysOnTop*(enabled: bool) =
  gBoard.alwaysOnTop = enabled
  if gWin.hwnd != 0:
    setWindowTopmost(gWin.hwnd, enabled)

proc windowRect*(): tuple[x, y, w, h: int] =
  var windowBounds: RECT
  if gWin.hwnd == 0 or GetWindowRect(gWin.hwnd, addr windowBounds) == 0: return (0, 0, 0, 0)
  (windowBounds.left.int, windowBounds.top.int, (windowBounds.right - windowBounds.left).int,
   (windowBounds.bottom - windowBounds.top).int)

# ---------------------------------------------------------------- painting

proc paint() =
  let hwnd = gWin.hwnd
  if hwnd == 0 or gBoard.width <= 0 or gBoard.height <= 0: return
  if gWin.canvas.gpu.deviceContext == nil:
    if not initGpu(gWin.canvas.gpu, hwnd, gBoard.width, gBoard.height, brushColors(gBoard.palette)):
      return
    gWin.canvas.gpuThemeGen = gBoard.themeGen
    buildFonts(gWin.canvas)
    clearTextCache()
  if not resizeGpu(gWin.canvas.gpu, gBoard.width, gBoard.height):
    releaseGpu(gWin.canvas.gpu); freeFonts(gWin.canvas); clearTextCache(); requestRender(); return
  if gWin.canvas.gpuThemeGen != gBoard.themeGen:
    if setBrushColors(gWin.canvas.gpu, brushColors(gBoard.palette)): gWin.canvas.gpuThemeGen = gBoard.themeGen
  gWin.canvas.gpu.beginFrame()
  drawFrame(gWin.canvas, gBoard)
  let drawResult = gWin.canvas.gpu.endDrawFrame()   # HRESULT
  if drawResult < 0:
    # device lost / target must be rebuilt: drop everything, next paint re-inits
    releaseGpu(gWin.canvas.gpu); freeFonts(gWin.canvas); clearTextCache(); requestRender(); return
  discard gWin.canvas.gpu.presentFrame()

# ---------------------------------------------------------------- input

proc showMenu(x, y: int32, target: int) =
  ## `target` = board index of the article under the cursor (-1 = none): adds the feedback entries.
  let menu = CreatePopupMenu()
  let entries = gBoard.menuEntries(target)
  for entry in entries:
    if entry.separator:
      discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
    else:
      discard AppendMenuW(menu, UINT(MF_STRING or (if entry.checked: MF_CHECKED else: 0)),
                          UINT_PTR(MenuBase + ord(entry.command)), entry.label)
  discard SetForegroundWindow(gWin.hwnd)
  let chosenCommand = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, x, y, 0, gWin.hwnd, nil).int
  discard DestroyMenu(menu)
  if chosenCommand >= MenuBase and chosenCommand - MenuBase <= ord(high(MenuCommand)):
    runMenuCommand(gBoard, MenuCommand(chosenCommand - MenuBase), target)

proc openUrl(url: string) =
  if url.len > 0:
    discard ShellExecuteW(HWND(0), newWideCString("open"), newWideCString(url), nil, nil, SW_SHOWNORMAL)

const
  WmTray = WM_APP + ord(high(UiEvent)) + 1   # notification-area icon callback
  TrayId = 1.UINT
  TrayMenuOpen = 1
  TrayMenuQuit = 2

proc trayIconData(hwnd: HWND): NOTIFYICONDATAW =
  result.cbSize = DWORD(sizeof(NOTIFYICONDATAW))
  result.hWnd = hwnd
  result.uID = TrayId

proc trayAdd(hwnd: HWND) =
  var nid = trayIconData(hwnd)
  nid.uFlags = NIF_ICON or NIF_MESSAGE or NIF_TIP
  nid.uCallbackMessage = WmTray
  nid.hIcon = LoadIconW(0, IDI_APPLICATION)   # the window class' icon
  for i, ch in "Newsboard": nid.szTip[i] = cast[uint16](ch)
  discard Shell_NotifyIconW(NIM_ADD, addr nid)

proc trayRemove(hwnd: HWND) =
  var nid = trayIconData(hwnd)
  discard Shell_NotifyIconW(NIM_DELETE, addr nid)

proc restoreFromTray(hwnd: HWND) =
  trayRemove(hwnd)
  discard ShowWindow(hwnd, SW_SHOW)
  discard SetForegroundWindow(hwnd)

proc showTrayMenu(hwnd: HWND) =
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, TrayMenuOpen, tr("Open"))
  discard AppendMenuW(menu, MF_STRING, TrayMenuQuit, tr("Quit"))
  var cursor: POINT
  discard GetCursorPos(addr cursor)
  discard SetForegroundWindow(hwnd)   # without it the menu does not close when clicking elsewhere
  let chosen = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, cursor.x, cursor.y, 0, hwnd, nil).int
  discard DestroyMenu(menu)
  if chosen == TrayMenuOpen: restoreFromTray(hwnd)
  elif chosen == TrayMenuQuit:
    restoreFromTray(hwnd)
    if not gBoard.onQuit.isNil: gBoard.onQuit() else: discard DestroyWindow(hwnd)

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    gWin.hwnd = hwnd
    gBoard.ready = true
    gBoard.wakeTarget = int(hwnd)
    var clientRect: RECT
    discard GetClientRect(hwnd, addr clientRect)
    gBoard.width = clientRect.right; gBoard.height = clientRect.bottom
    discard SetTimer(hwnd, TimerTick, UINT(TickMs), nil)
    if not gBoard.loaded: discard SetTimer(hwnd, TimerSkeleton, UINT(SkeletonMs), nil)
    discard enableBlurBehind(hwnd)   # frosted glass (Windows 10/11); without it the tint is just translucent
    result = 0
  of WM_SIZE:
    onSize(gBoard, LOWORD(lParam).int32, HIWORD(lParam).int32)
    setRoundedRegion(hwnd, gBoard.width, gBoard.height, WindowRadius.int32)
    result = 0
  of WM_NCCALCSIZE:
    result = 0   # the client area is the whole window: WS_THICKFRAME (needed for sizing) must not draw a frame
  of WM_GETMINMAXINFO:
    let minMaxInfo = cast[ptr MINMAXINFO](lParam)
    minMaxInfo.ptMinTrackSize = POINT(x: MinWindowWidth, y: MinWindowHeight)
    result = 0
  of WM_PAINT:
    discard ValidateRect(hwnd, nil)
    paint()
    result = 0
  of WM_ERASEBKGND:
    result = 1
  of WM_NCHITTEST:
    var clientPoint = POINT(x: LONG(GET_X_LPARAM(lParam)), y: LONG(GET_Y_LPARAM(lParam)))
    discard ScreenToClient(hwnd, addr clientPoint)
    let x = clientPoint.x; let y = clientPoint.y
    let left = x < ResizeBorder; let right = x >= gBoard.width - ResizeBorder
    let top = y < ResizeBorder; let bottom = y >= gBoard.height - ResizeBorder
    if top and left: result = HTTOPLEFT
    elif top and right: result = HTTOPRIGHT
    elif bottom and left: result = HTBOTTOMLEFT
    elif bottom and right: result = HTBOTTOMRIGHT
    elif left: result = HTLEFT
    elif right: result = HTRIGHT
    elif top: result = HTTOP
    elif bottom: result = HTBOTTOM
    elif gBoard.isDragZone(x.float32, y.float32): result = HTCAPTION
    else: result = HTCLIENT
  of WM_LBUTTONDOWN:
    gWin.pressing = true; gWin.dragging = false; gWin.dragMoved = false
    discard GetCursorPos(addr gWin.pressScreen)
    discard SetCapture(hwnd)
    discard SetTimer(hwnd, TimerHold, UINT(HoldMs), nil)
    result = 0
  of WM_CAPTURECHANGED:
    discard KillTimer(hwnd, TimerHold)
    gWin.pressing = false
    if gWin.dragging:
      gWin.dragging = false
      if not gBoard.onGeom.isNil: gBoard.onGeom()
    result = 0
  of WM_MOUSEMOVE:
    if gWin.pressing:
      var cursor: POINT
      discard GetCursorPos(addr cursor)
      let dx = cursor.x - gWin.pressScreen.x; let dy = cursor.y - gWin.pressScreen.y
      if gWin.dragging:
        if abs(dx) > HoldSlop or abs(dy) > HoldSlop: gWin.dragMoved = true
        discard SetWindowPos(hwnd, HWND(0), gWin.dragOrigin.x + dx, gWin.dragOrigin.y + dy, 0, 0,
                             SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)
        return 0
      elif abs(dx) > HoldSlop or abs(dy) > HoldSlop:
        discard KillTimer(hwnd, TimerHold)   # moved too soon: an ordinary click or a scroll gesture, not a long press
    if not gWin.tracking:
      trackMouseLeave(hwnd)
      gWin.tracking = true
    updateHover(gBoard, xOf(lParam), yOf(lParam))
    result = 0
  of WM_MOUSELEAVE:
    gWin.tracking = false
    updateHover(gBoard, -1, -1)
    result = 0
  of WM_MOUSEWHEEL:
    if (LOWORD(wParam).int and MK_CONTROL) != 0:   # Ctrl + wheel: window opacity
      gWin.wheelAcc += int(cast[int16](uint16((wParam shr 16) and 0xFFFF)))   # signed high word: up > 0, down < 0
      let notches = gWin.wheelAcc div WHEEL_DELTA
      gWin.wheelAcc -= notches * WHEEL_DELTA
      if notches != 0: stepOpacity(gBoard, notches)
      result = 0
    else:
      result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_SETCURSOR:
    if LOWORD(lParam).int == HTCLIENT:
      if gWin.dragging:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
        return 1
      discard SetCursor(LoadCursorW(HINSTANCE(0), if gBoard.isHot(): IDC_HAND else: IDC_ARROW))
      result = 1
    else:
      result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_LBUTTONUP:
    gBoard.tipVisible = false
    let wasDragging = gWin.dragging and gWin.dragMoved
    discard KillTimer(hwnd, TimerHold)
    if gWin.pressing: discard ReleaseCapture()   # WM_CAPTURECHANGED ends the drag and reports the new geometry
    if wasDragging: return 0                     # a long press that moved the window is no click
    clickAt(gBoard, xOf(lParam), yOf(lParam))
    result = 0
  of WM_CONTEXTMENU:
    gBoard.tipVisible = false
    var x = GET_X_LPARAM(lParam)
    var y = GET_Y_LPARAM(lParam)
    if x == -1 and y == -1:
      let bounds = windowRect(); x = bounds.x; y = bounds.y
    var target = -1
    if not (x == -1 and y == -1):   # opened by mouse: which article is under the cursor?
      var clientPoint = POINT(x: LONG(x), y: LONG(y))
      discard ScreenToClient(hwnd, addr clientPoint)
      target = gBoard.articleAt(clientPoint.x.float32, clientPoint.y.float32)
    showMenu(x.int32, y.int32, target)
    result = 0
  of WM_EXITSIZEMOVE:
    if not gBoard.onGeom.isNil: gBoard.onGeom()
    result = 0
  of WM_TIMER:
    if wParam.int == TimerTick:
      if not gBoard.onTick.isNil: gBoard.onTick()
      requestRender() # relative timestamps age
    elif wParam.int == TimerSkeleton:
      if gBoard.loaded: discard KillTimer(hwnd, TimerSkeleton)
      else: requestRender()
    elif wParam.int == TimerFade:   # tab switch: redraw until the headlines are fully faded in
      if gBoard.fadeAlpha() >= 1: discard KillTimer(hwnd, TimerFade)
      requestRender()
    elif wParam.int == TimerRowAnim:   # new articles: redraw until the rows have settled
      if gBoard.rowAnimProgress() >= 1: discard KillTimer(hwnd, TimerRowAnim)
      requestRender()
    elif wParam.int == TimerHold:   # the button stayed down: switch to moving the window
      discard KillTimer(hwnd, TimerHold)
      if gWin.pressing:
        var bounds: RECT
        discard GetWindowRect(hwnd, addr bounds)
        gWin.dragOrigin = POINT(x: bounds.left, y: bounds.top)
        gWin.dragging = true
        gBoard.tipVisible = false
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEALL))
        requestRender()
    elif wParam.int == TimerTip:   # hovered long enough: show the row's tooltip
      discard KillTimer(hwnd, TimerTip)
      showTip(gBoard)
    result = 0
  of WM_SETTINGCHANGE:
    refreshSystemLanguage()   # "auto" follows the Windows display language
    refreshPalette(gBoard)
    result = DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_APP + 1 .. WM_APP + ord(high(UiEvent)):    # worker results (fetch, AI, embeddings, picture, topics, feed link, daemon read, merge step)
    discard handleUiEvent(gBoard, UiEvent(msg - WM_APP))
    result = 0
  of WmTray:
    if lParam == WM_LBUTTONUP: restoreFromTray(hwnd)
    elif lParam == WM_RBUTTONUP: showTrayMenu(hwnd)
    result = 0
  of WM_CLOSE:
    if not gBoard.onQuit.isNil: gBoard.onQuit() else: discard DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    trayRemove(hwnd)
    discard KillTimer(hwnd, TimerTick)
    releaseGpu(gWin.canvas.gpu)
    freeFonts(gWin.canvas)
    PostQuitMessage(0)
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc createMainWindow*(x, y, width, height: int32, onTop: bool, opacityPct: int = DefaultWindowOpacity): HWND =
  initBoard(gBoard, width, height, onTop, opacityPct)
  gBoard.imageMsg = uint32(ord(ueImageDone))
  gBoard.invalidate = proc () = (if gWin.hwnd != 0: discard InvalidateRect(gWin.hwnd, nil, FALSE))
  gBoard.setTipTimer = proc (start: bool) =
    if gWin.hwnd != 0:
      if start: discard SetTimer(gWin.hwnd, TimerTip, UINT(TipDelayMs), nil)
      else: discard KillTimer(gWin.hwnd, TimerTip)
  gBoard.stopSkeleton = proc () = (if gWin.hwnd != 0: discard KillTimer(gWin.hwnd, TimerSkeleton))
  gBoard.startFade = proc () = (if gWin.hwnd != 0: discard SetTimer(gWin.hwnd, TimerFade, UINT(TabFadeFrameMs), nil))
  gBoard.startRowAnim = proc () = (if gWin.hwnd != 0: discard SetTimer(gWin.hwnd, TimerRowAnim, UINT(TabFadeFrameMs), nil))
  gBoard.openUrl = openUrl
  gBoard.onTray = proc () =
    trayAdd(gWin.hwnd)
    discard ShowWindow(gWin.hwnd, SW_HIDE)
  gBoard.decodeImage = decodeImageFile

  discard registerWindowClass(ClassName, wndProc, UINT(CS_HREDRAW or CS_VREDRAW), icon = true)

  var extendedStyle = DWORD(WS_EX_NOREDIRECTIONBITMAP or WS_EX_APPWINDOW)
  if onTop: extendedStyle = extendedStyle or DWORD(WS_EX_TOPMOST)
  result = CreateWindowExW(extendedStyle, ClassName, "Newsboard",
                           DWORD(WS_POPUP or WS_THICKFRAME or WS_VISIBLE or WS_MINIMIZEBOX or WS_SYSMENU),
                           x, y, width, height, 0, 0, GetModuleHandleW(nil), nil)
