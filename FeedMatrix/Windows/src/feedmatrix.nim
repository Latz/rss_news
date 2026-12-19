## FeedMatrix (Windows) entry point: opens the database and the main window (Win32 + Direct2D, see feedmatrix/app.nim), then
## runs the message loop. `feedmatrix.exe --import-opml <file>` imports the feeds of an OPML file and exits (result on the
## console it was started from).
import std/os
import winim/lean
import feedcore/appdata
import store, opml, fulltext, feedsfile, migrate
import ../../common/src/feedmatrix/app
import feedmatrix/win
import feedmatrix/dialogstyle
from feedmatrix/logwin import logDialogMessage
from glassui/glassdialog import glassKeyboardNav
from ../../common/src/feedmatrix/state import activePalette
import gfx

const WM_DPICHANGED = 0x02E0

# The program icon (taskbar, title bar, Explorer): feedmatrix.ico (made from ../common/icon2.png) as resource 1.
const iconObject = currentSourcePath.parentDir / "feedmatrix_icon.o"
const windres = gorgeEx("windres -O coff -o \"" & iconObject & "\" \"" & currentSourcePath.parentDir / "feedmatrix.rc" & "\"")
static: doAssert windres.exitCode == 0, "windres failed: " & windres.output
{.link: iconObject.}

var mouseTracked = false

proc say(text: string) =
  ## Writes to the redirected stdout (pipe/file) or else the console the program was started from; a GUI exe has neither by default.
  discard AttachConsole(ATTACH_PARENT_PROCESS)
  var outputHandle = GetStdHandle(STD_OUTPUT_HANDLE)
  if outputHandle == 0 or outputHandle == INVALID_HANDLE_VALUE:
    outputHandle = CreateFileW(newWideCString("CONOUT$"), GENERIC_WRITE, FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0)
  var written: DWORD
  let line = text & "\r\n"
  discard WriteFile(outputHandle, unsafeAddr line[0], DWORD(line.len), addr written, nil)

proc importCommand(database: PDb, path: string) =
  try:
    let importResult = database.importOpml(readFile(path))
    writeFileAtomic(appDataFile("feedmatrix", "feeds.json"), database.feedsToJson())   # else the next start would apply the old file
    say("imported " & $importResult.feeds & " feeds, " & $importResult.folders & " new folders, " & $importResult.skipped & " skipped")
  except CatchableError as error:
    say("import failed: " & error.msg)
    quit(1)

proc keyOf(virtualKey: int): Key =
  case virtualKey
  of VK_DOWN.int: kDown
  of VK_UP.int: kUp
  of VK_NEXT.int: kPageDown
  of VK_PRIOR.int: kPageUp
  of VK_HOME.int: kHome
  of VK_END.int: kEnd
  of VK_RETURN.int: kEnter
  of VK_ESCAPE.int: kEsc
  of VK_TAB.int: (if (GetKeyState(VK_SHIFT) and 0x8000) != 0: kBackTab else: kTab)
  of VK_F1.int: kF1
  of VK_F2.int: kF2
  of VK_F5.int: kF5
  of VK_F9.int: kF9
  of VK_F11.int: kF11
  of VK_DELETE.int: kDelete
  of '0'.ord .. '9'.ord: kLetter   # Ctrl+0; plain digits still come as characters (counts)
  of VK_LEFT.int: kLeft
  of VK_RIGHT.int: kRight
  of VK_SPACE.int: (if (GetKeyState(VK_SHIFT) and 0x8000) != 0: kShiftSpace else: kSpace)
  of 'A'.ord .. 'Z'.ord: kLetter
  else: kNone

proc lowWord(lParam: LPARAM): float32 = float32(cast[int16](lParam and 0xFFFF))
proc highWord(lParam: LPARAM): float32 = float32(cast[int16]((lParam shr 16) and 0xFFFF))

proc mouseMessage(windowHandle: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM): tuple[handled: bool, returnValue: LRESULT] =
  ## Wheel, moves, clicks, border dragging and its cursor; handled = false: DefWindowProc's turn.
  result = (true, 0.LRESULT)
  case message
  of WM_MOUSEWHEEL:
    var point = POINT(x: int32(lowWord(lParam)), y: int32(highWord(lParam)))
    ScreenToClient(windowHandle, addr point)
    appWheel(int(cast[int16]((wParam shr 16) and 0xFFFF)) div 120, (wParam and MK_CONTROL) != 0, point.x.float32)
  of WM_MOUSEMOVE:
    if not mouseTracked:
      var trackMouseEvent = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: windowHandle)
      mouseTracked = TrackMouseEvent(addr trackMouseEvent) != 0
    appMouseMove(lowWord(lParam), highWord(lParam))
  of WM_MOUSELEAVE:
    mouseTracked = false
    appMouseLeave()
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    appClick(lowWord(lParam), highWord(lParam), message == WM_LBUTTONDBLCLK)
    SetCapture(windowHandle)   # a pane border being dragged keeps the mouse outside the window
  of WM_LBUTTONUP:
    ReleaseCapture()
    appMouseUp()
  of WM_RBUTTONUP:
    var screenPoint = POINT(x: int32(lowWord(lParam)), y: int32(highWord(lParam)))
    ClientToScreen(windowHandle, addr screenPoint)
    appRightClick(lowWord(lParam), highWord(lParam), screenPoint.x, screenPoint.y)
  of WM_SETCURSOR:
    var point: POINT
    GetCursorPos(addr point)
    ScreenToClient(windowHandle, addr point)
    if (lParam and 0xFFFF) != HTCLIENT: return (false, 0.LRESULT)
    if appOverBorder(point.x.float32): SetCursor(LoadCursor(0, IDC_SIZEWE))
    elif appOverTitle(point.x.float32, point.y.float32): SetCursor(LoadCursor(0, IDC_HAND))
    else: return (false, 0.LRESULT)
    result.returnValue = 1
  else: result.handled = false

proc wndProc(windowHandle: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let mouse = mouseMessage(windowHandle, message, wParam, lParam)
  if mouse.handled: return mouse.returnValue
  case message
  of WM_MOUSEACTIVATE:   # the click that brings the window back only activates it; else it moved the focus to the pane under it
    if (lParam and 0xFFFF) == HTCLIENT: return MA_ACTIVATEANDEAT
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    BeginPaint(windowHandle, addr paintStruct)
    appRender()
    EndPaint(windowHandle, addr paintStruct)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    gfxResize(uint32(lParam and 0xFFFF), uint32((lParam shr 16) and 0xFFFF))
    invalidate()
    return 0
  of WM_KEYDOWN:
    if wParam.int == VK_INSERT.int and (GetKeyState(VK_SHIFT) and 0x8000) != 0:
      appChar(22)   # Shift-Insert pastes like Ctrl-V
      return 0
    let key = keyOf(wParam.int)
    if key != kNone and appKey(key, if key == kLetter: char(wParam.int) else: '\0'): return 0
  of WM_CHAR:
    appChar(wParam.int)
    return 0
  of WM_SYSKEYDOWN:   # Alt+1/2/3 focus a pane; the rest (Alt+F4 ...) stays with DefWindowProc
    if wParam.int in '1'.ord .. '3'.ord:
      appFocusPane(wParam.int - '0'.ord)
      return 0
  of WM_SYSCHAR:      # no beep for the Alt+digit just handled
    if wParam.int in '1'.ord .. '3'.ord: return 0
  of WM_CONTEXTMENU:  # the menu key or Shift-F10 (lParam -1): the selected feed's menu, as a right click on its row
    if lParam == -1:
      let point = appMenuPoint()
      if point.ok:
        var screenPoint = POINT(x: int32(point.x), y: int32(point.y))
        ClientToScreen(windowHandle, addr screenPoint)
        appRightClick(point.x, point.y, screenPoint.x, screenPoint.y)
      return 0
  of WM_TIMER:
    appTimer(wParam.int)
    return 0
  of WM_FILECHANGED:
    appFilesChanged()
    return 0
  of WM_DPICHANGED:
    appSetDpi(float32(wParam and 0xFFFF) / 96)
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(windowHandle, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    invalidate()
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProc(windowHandle, message, wParam, lParam)

proc createMainWindow(): HWND =
  ## Registers the window class and creates the (still hidden) main window.
  let instance = GetModuleHandle(nil)
  var windowClass: WNDCLASSEX
  windowClass.cbSize = UINT(sizeof(WNDCLASSEX))
  windowClass.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = instance
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.hIcon = LoadIcon(instance, MAKEINTRESOURCE(1))
  windowClass.hIconSm = HICON(LoadImage(instance, MAKEINTRESOURCE(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0))
  windowClass.hbrBackground = CreateSolidBrush(RGB(activePalette.bg shr 16 and 0xff, activePalette.bg shr 8 and 0xff, activePalette.bg and 0xff))
  windowClass.lpszClassName = L"FeedMatrixGridWnd"
  RegisterClassEx(addr windowClass)
  CreateWindowEx(0, L"FeedMatrixGridWnd", L"FeedMatrix", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 1600, 900, 0, 0, instance, nil)

proc windowDpi(user32: HMODULE, windowHandle: HWND): float32 =
  ## The window's scale (1 = 96 dpi); 1 on Windows versions without GetDpiForWindow.
  let getDpi = cast[proc(windowHandle: HWND): UINT {.stdcall.}](GetProcAddress(user32, "GetDpiForWindow"))
  if getDpi != nil: float32(getDpi(windowHandle)) / 96 else: 1'f32

proc centerWindow(windowHandle: HWND, dpi: float32) =
  ## 1500 x 900 (scaled), at most the work area, in its middle.
  var workArea: RECT
  SystemParametersInfo(SPI_GETWORKAREA, 0, addr workArea, 0)
  let windowWidth = min(int32(1500 * dpi), workArea.right - workArea.left)
  let windowHeight = min(int32(900 * dpi), workArea.bottom - workArea.top)
  SetWindowPos(windowHandle, 0, workArea.left + (workArea.right - workArea.left - windowWidth) div 2,
               workArea.top + (workArea.bottom - workArea.top - windowHeight) div 2, windowWidth, windowHeight, SWP_NOZORDER)

proc main() =
  takeOverOldData(getConfigDir())
  let database = openStore(appDataFile("feedmatrix", "feedmatrix.db"))
  if paramCount() == 2 and paramStr(1) == "--import-opml":
    importCommand(database, paramStr(2))
    close(database)
    return
  database.ensureCache()
  let user32 = LoadLibraryA("user32.dll")
  let setAware = cast[proc(flag: int): int32 {.stdcall.}](GetProcAddress(user32, "SetProcessDpiAwarenessContext"))
  if setAware != nil: discard setAware(-4)
  if not d2dPreload():
    MessageBox(0, L"Direct2D/DirectWrite is not available.", L"FeedMatrix", MB_ICONERROR)
    return
  glassKeyboardNav = true   # every dialog of the FeedMatrix works without the mouse
  installDialogStyle()
  let stateFile = appDataFile("feedmatrix", "feedstate.json")
  appInit(database, stateFile.parentDir, stateFile)
  hwnd = createMainWindow()
  titleBar(activePalette.dark, activePalette.bg)
  let dpi = windowDpi(user32, hwnd)
  let (fontName, fontPx) = appFont(dpi)
  maxLayouts = 1500   # a full-screen frame draws a few hundred strings; the default 4000 keeps ~5 MB more
  if not gfxInit(cast[pointer](hwnd), fontName, fontPx):
    MessageBox(0, L"Direct2D/DirectWrite initialisation failed.", L"FeedMatrix", MB_ICONERROR)
    return
  centerWindow(hwnd, dpi)
  appRender()                    # the first frame is drawn while the window is still hidden
  ShowWindow(hwnd, SW_SHOW)
  appShown()
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    if logDialogMessage(msg): continue   # the log window: Tab between its filter box and its text, Esc closes it
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)
  close(database)

when isMainModule:
  main()
