## SignalGrid - keyboard-first, ultra-dense RSS/Atom terminal. Windows shell: Win32 window + Direct2D/DirectWrite.
## The application itself is common/src/app.nim; this file is the window procedure and the start-up.
import winim/lean
import http, gfx, uitypes, platform, app

const WM_DPICHANGED = 0x02E0

var
  mouseTracked = false           # WM_MOUSELEAVE is requested
  preloader: Thread[void]

proc keyOf(vk: int): Key =
  case vk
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

proc wndProc(h: HWND, m: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case m
  of WM_PAINT:
    var ps: PAINTSTRUCT
    BeginPaint(h, addr ps)
    appRender()
    EndPaint(h, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    gfxResize(uint32(lp and 0xFFFF), uint32((lp shr 16) and 0xFFFF))
    invalidate()
    return 0
  of WM_KEYDOWN:
    let k = keyOf(wp.int)
    if k != kNone and appKey(k, if k == kLetter: char(wp.int) else: '\0'): return 0
  of WM_CHAR:
    appChar(wp.int)
    return 0
  of WM_TIMER:
    appTimer(wp.int)
    return 0
  of WM_MOUSEWHEEL:
    let delta = int(cast[int16]((wp shr 16) and 0xFFFF))
    var pt: POINT
    GetCursorPos(addr pt)
    ScreenToClient(h, addr pt)
    appWheel(delta div 120, (wp and 0x8) != 0, pt.x.float32)
    return 0
  of WM_MOUSEMOVE:
    if not mouseTracked:
      var tme = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: h)
      mouseTracked = TrackMouseEvent(addr tme) != 0
    appMouseMove(float32(cast[int16](lp and 0xFFFF)), float32(cast[int16]((lp shr 16) and 0xFFFF)))
    return 0
  of WM_MOUSELEAVE:
    mouseTracked = false
    appMouseLeave()
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    appClick(float32(cast[int16](lp and 0xFFFF)), float32(cast[int16]((lp shr 16) and 0xFFFF)), m == WM_LBUTTONDBLCLK)
    return 0
  of WM_DPICHANGED:
    appSetDpi(float32(wp and 0xFFFF) / 96)
    let r = cast[ptr RECT](lp)
    SetWindowPos(h, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    invalidate()
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else:
    let k = uiMsgOf(m)
    if k >= ord(UiMsg.low) and k <= ord(UiMsg.high):
      appUiMsg(UiMsg(k))
      return 0
  DefWindowProc(h, m, wp, lp)

proc preloadMain() {.thread.} =
  discard d2dPreload()
  discard httpPreload()

proc main() =
  createThread(preloader, preloadMain)
  let u32 = LoadLibraryA("user32.dll")
  let setAware = cast[proc(a: int): int32 {.stdcall.}](GetProcAddress(u32, "SetProcessDpiAwarenessContext"))
  if setAware != nil: discard setAware(-4)
  mark("main")
  appInit()
  var dpi = 1.0'f32

  mark("pre-class")
  let inst = GetModuleHandle(nil)
  var wc: WNDCLASSEX
  wc.cbSize = UINT(sizeof(WNDCLASSEX))
  wc.style = CS_HREDRAW or CS_VREDRAW or CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = inst
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.hbrBackground = CreateSolidBrush(RGB(13, 14, 17))
  wc.lpszClassName = L"SignalGridWnd"
  RegisterClassEx(addr wc)
  mark("class-registered")
  hwnd = CreateWindowEx(0, L"SignalGridWnd", L"SignalGrid", WS_OVERLAPPEDWINDOW,
                        CW_USEDEFAULT, CW_USEDEFAULT, 1600, 900, 0, 0, inst, nil)
  mark("window-created")
  let dwm = LoadLibraryA("dwmapi.dll")
  if dwm != 0:
    let setAttr = cast[proc(h: HWND, a: DWORD, v: pointer, s: DWORD): int32 {.stdcall.}](GetProcAddress(dwm, "DwmSetWindowAttribute"))
    if setAttr != nil:
      var dark = 1'i32
      discard setAttr(hwnd, 20, addr dark, 4)           # dark title bar
      var cap = 0x00110e0d'i32                         # caption colour (Win11): #0d0e11 as BGR
      discard setAttr(hwnd, 35, addr cap, 4)
  let gd = cast[proc(h: HWND): UINT {.stdcall.}](GetProcAddress(u32, "GetDpiForWindow"))
  if gd != nil: dpi = float32(gd(hwnd)) / 96
  joinThread(preloader)
  mark("libs-ready")
  let (fontName, fontPx) = appFont(dpi)
  if not gfxInit(cast[pointer](hwnd), fontName, fontPx):
    MessageBox(0, L"Direct2D/DirectWrite initialisation failed.", L"SignalGrid", MB_ICONERROR)
    return
  mark("d2d-ready")
  # window was created at default DPI scaling; resize to the physical-pixel size we want
  var wa: RECT
  SystemParametersInfo(SPI_GETWORKAREA, 0, addr wa, 0)
  let ww = min(int32(1500 * dpi), wa.right - wa.left)
  let wh = min(int32(900 * dpi), wa.bottom - wa.top)
  SetWindowPos(hwnd, 0, wa.left + (wa.right - wa.left - ww) div 2, wa.top + (wa.bottom - wa.top - wh) div 2,
               ww, wh, SWP_NOZORDER)
  appRender()                    # first frame is drawn while the window is still hidden
  ShowWindow(hwnd, SW_SHOW)
  appShown()

  var mm: MSG
  while GetMessage(addr mm, 0, 0, 0) > 0:
    TranslateMessage(addr mm)
    DispatchMessage(addr mm)

main()
