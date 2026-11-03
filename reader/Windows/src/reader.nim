## Reader (Windows) entry point: opens the database and the main window (Win32 + Direct2D, see reader/app.nim), then
## runs the message loop. `reader.exe --import-opml <file>` imports the feeds of an OPML file and exits (result on the
## console it was started from).
import std/os
import winim/lean
import feedcore/appdata
import store, opml, fulltext, feedsfile
import reader/[app, win]
import ../../../SignalGrid/Windows/src/gfx

const WM_DPICHANGED = 0x02E0

var mouseTracked = false

proc say(text: string) =
  ## Writes to the redirected stdout (pipe/file) or else the console the program was started from; a GUI exe has neither by default.
  discard AttachConsole(ATTACH_PARENT_PROCESS)
  var h = GetStdHandle(STD_OUTPUT_HANDLE)
  if h == 0 or h == INVALID_HANDLE_VALUE:
    h = CreateFileW(newWideCString("CONOUT$"), GENERIC_WRITE, FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0)
  var written: DWORD
  let line = text & "\r\n"
  discard WriteFile(h, unsafeAddr line[0], DWORD(line.len), addr written, nil)

proc importCommand(db: PDb, path: string) =
  try:
    let res = db.importOpml(readFile(path))
    writeFileAtomic(appDataFile("reader", "feeds.json"), db.feedsToJson())   # else the next start would apply the old file
    say("imported " & $res.feeds & " feeds, " & $res.folders & " new folders, " & $res.skipped & " skipped")
  except CatchableError as e:
    say("import failed: " & e.msg)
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
  of VK_TAB.int: kTab
  of VK_F1.int: kF1
  of VK_LEFT.int: kLeft
  of VK_RIGHT.int: kRight
  of VK_SPACE.int: kSpace
  of 'A'.ord .. 'Z'.ord: kLetter
  else: kNone

proc lowWord(lParam: LPARAM): float32 = float32(cast[int16](lParam and 0xFFFF))
proc highWord(lParam: LPARAM): float32 = float32(cast[int16]((lParam shr 16) and 0xFFFF))

proc mouseMessage(h: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM): tuple[handled: bool, res: LRESULT] =
  ## Wheel, moves, clicks, border dragging and its cursor; handled = false: DefWindowProc's turn.
  result = (true, 0.LRESULT)
  case message
  of WM_MOUSEWHEEL:
    var point = POINT(x: int32(lowWord(lParam)), y: int32(highWord(lParam)))
    ScreenToClient(h, addr point)
    appWheel(int(cast[int16]((wParam shr 16) and 0xFFFF)) div 120, (wParam and MK_CONTROL) != 0, point.x.float32)
  of WM_MOUSEMOVE:
    if not mouseTracked:
      var tme = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: h)
      mouseTracked = TrackMouseEvent(addr tme) != 0
    appMouseMove(lowWord(lParam), highWord(lParam))
  of WM_MOUSELEAVE:
    mouseTracked = false
    appMouseLeave()
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    appClick(lowWord(lParam), highWord(lParam), message == WM_LBUTTONDBLCLK)
    SetCapture(h)   # a pane border being dragged keeps the mouse outside the window
  of WM_LBUTTONUP:
    ReleaseCapture()
    appMouseUp()
  of WM_SETCURSOR:
    var point: POINT
    GetCursorPos(addr point)
    ScreenToClient(h, addr point)
    if (lParam and 0xFFFF) != HTCLIENT or not appOverBorder(point.x.float32): return (false, 0.LRESULT)
    SetCursor(LoadCursor(0, IDC_SIZEWE))
    result.res = 1
  else: result.handled = false

proc wndProc(h: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let mouse = mouseMessage(h, message, wParam, lParam)
  if mouse.handled: return mouse.res
  case message
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    BeginPaint(h, addr paintStruct)
    appRender()
    EndPaint(h, addr paintStruct)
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
    let k = keyOf(wParam.int)
    if k != kNone and appKey(k, if k == kLetter: char(wParam.int) else: '\0'): return 0
  of WM_CHAR:
    appChar(wParam.int)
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
    SetWindowPos(h, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    invalidate()
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProc(h, message, wParam, lParam)

proc createMainWindow(): HWND =
  ## Registers the window class and creates the (still hidden) main window.
  let inst = GetModuleHandle(nil)
  var windowClass: WNDCLASSEX
  windowClass.cbSize = UINT(sizeof(WNDCLASSEX))
  windowClass.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = inst
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.hbrBackground = CreateSolidBrush(RGB(13, 14, 17))
  windowClass.lpszClassName = L"ReaderGridWnd"
  RegisterClassEx(addr windowClass)
  CreateWindowEx(0, L"ReaderGridWnd", L"reader", WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 1600, 900, 0, 0, inst, nil)

proc darkTitleBar(h: HWND) =
  let dwm = LoadLibraryA("dwmapi.dll")
  if dwm == 0: return
  let setAttr = cast[proc(h: HWND, a: DWORD, v: pointer, s: DWORD): int32 {.stdcall.}](GetProcAddress(dwm, "DwmSetWindowAttribute"))
  if setAttr == nil: return
  var dark = 1'i32
  discard setAttr(h, 20, addr dark, 4)             # dark title bar
  var caption = 0x00110e0d'i32                     # caption colour (Win11): #0d0e11 as BGR
  discard setAttr(h, 35, addr caption, 4)

proc windowDpi(u32: HMODULE, h: HWND): float32 =
  ## The window's scale (1 = 96 dpi); 1 on Windows versions without GetDpiForWindow.
  let getDpi = cast[proc(h: HWND): UINT {.stdcall.}](GetProcAddress(u32, "GetDpiForWindow"))
  if getDpi != nil: float32(getDpi(h)) / 96 else: 1'f32

proc centerWindow(h: HWND, dpi: float32) =
  ## 1500 x 900 (scaled), at most the work area, in its middle.
  var workArea: RECT
  SystemParametersInfo(SPI_GETWORKAREA, 0, addr workArea, 0)
  let windowWidth = min(int32(1500 * dpi), workArea.right - workArea.left)
  let windowHeight = min(int32(900 * dpi), workArea.bottom - workArea.top)
  SetWindowPos(h, 0, workArea.left + (workArea.right - workArea.left - windowWidth) div 2,
               workArea.top + (workArea.bottom - workArea.top - windowHeight) div 2, windowWidth, windowHeight, SWP_NOZORDER)

proc main() =
  let db = openStore(appDataFile("reader", "reader.db"))
  if paramCount() == 2 and paramStr(1) == "--import-opml":
    importCommand(db, paramStr(2))
    close(db)
    return
  db.ensureCache()
  let u32 = LoadLibraryA("user32.dll")
  let setAware = cast[proc(a: int): int32 {.stdcall.}](GetProcAddress(u32, "SetProcessDpiAwarenessContext"))
  if setAware != nil: discard setAware(-4)
  if not d2dPreload():
    MessageBox(0, L"Direct2D/DirectWrite is not available.", L"reader", MB_ICONERROR)
    return
  let stateFile = appDataFile("reader", "feedstate.json")
  appInit(db, stateFile.parentDir, stateFile)
  hwnd = createMainWindow()
  darkTitleBar(hwnd)
  let dpi = windowDpi(u32, hwnd)
  let (fontName, fontPx) = appFont(dpi)
  if not gfxInit(cast[pointer](hwnd), fontName, fontPx):
    MessageBox(0, L"Direct2D/DirectWrite initialisation failed.", L"reader", MB_ICONERROR)
    return
  centerWindow(hwnd, dpi)
  appRender()                    # the first frame is drawn while the window is still hidden
  ShowWindow(hwnd, SW_SHOW)
  appShown()
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)
  close(db)

when isMainModule:
  main()
