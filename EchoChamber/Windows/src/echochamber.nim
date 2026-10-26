## EchoChamber - Win32 window and Direct2D target around the shared application in ../../common/src/app.nim.
## Message-driven (no idle timers): every event goes into an `app*` entry point, which asks for a repaint through
## platform.requestRedraw.
import std/[unicode, strutils, os]
import winim/lean
import winim/inc/shellapi
import winsys
import d2d except rgb, rect
import uitypes, platform, gfx, app

{.passL: "echochamber.res".}   # the icon resource (echochamber.rc via windres, see build-*.bat); linked from the cwd

proc DwmSetWindowAttribute(h: HWND, attribute: DWORD, value: pointer, size: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetProcessDpiAwarenessContext(context: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const WM_DPICHANGED = 0x02E0

var tracking = false

let traceOn = existsEnv("ECHO_TRACE")

proc stage(name: string) =
  ## ECHO_TRACE=1: append "ms since process creation  stage" to %TEMP%\echochamber_trace.txt
  if not traceOn: return
  var c, e, k, u, now: FILETIME
  discard GetProcessTimes(GetCurrentProcess(), addr c, addr e, addr k, addr u)
  GetSystemTimeAsFileTime(addr now)
  let t0 = (uint64(c.dwHighDateTime) shl 32) or uint64(c.dwLowDateTime)
  let t1 = (uint64(now.dwHighDateTime) shl 32) or uint64(now.dwLowDateTime)
  let file = open(getTempDir() / "echochamber_trace.txt", fmAppend)
  file.writeLine($(int((t1 - t0) div 10000)) & " ms  " & name)
  file.close()

proc refreshTheme() =
  let dark = systemUsesDark()
  appSetDark(dark)
  var flag: DWORD = if dark: 1 else: 0
  discard DwmSetWindowAttribute(gHwnd, 20, addr flag, 4)

proc clipboardText(): string =
  if OpenClipboard(gHwnd) == 0: return
  defer: CloseClipboard()
  let h = GetClipboardData(CF_UNICODETEXT)
  if h == 0: return
  let locked = cast[PWCHAR](GlobalLock(h))
  if locked == nil: return
  result = $locked
  GlobalUnlock(h)

proc dip(lParam: LPARAM): (float32, float32) =
  (float32(GET_X_LPARAM(lParam)) / gScale, float32(GET_Y_LPARAM(lParam)) / gScale)

proc wndProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if traceOn and msg != WM_NCHITTEST and msg != WM_SETCURSOR: stage("msg 0x" & toHex(int(msg), 4))
  let (isUi, event) = uiMsgOf(msg)
  if isUi:
    appUiMsg(event)
    return 0
  case msg
  of WM_PAINT:
    appRender()
    ValidateRect(h, nil)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      gfxResize(int(LOWORD(lParam)), int(HIWORD(lParam)))
      appResize(float32(LOWORD(lParam)) / gScale, float32(HIWORD(lParam)) / gScale)
      requestRedraw()
    return 0
  of WM_CHAR:
    if wParam == 8: appKey(kBackspace)
    else: appChar(int(wParam))
    return 0
  of WM_MOUSEMOVE:
    let (x, y) = dip(lParam)
    if not tracking:
      trackMouseLeave(h); tracking = true
    appMouseMove(x, y)
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    appMouseLeave()
    return 0
  of WM_SETCURSOR:
    if int(LOWORD(lParam)) == HTCLIENT:
      SetCursor(LoadCursorW(0, if appCursor() == cuHand: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_LBUTTONDOWN:
    let (x, y) = dip(lParam)
    appMouseDown(x, y)
    return 0
  of WM_RBUTTONUP:
    appRightUp()
    return 0
  of WM_MOUSEWHEEL:
    appWheel(float32(GET_WHEEL_DELTA_WPARAM(wParam)) / 120, (GET_KEYSTATE_WPARAM(wParam) and MK_CONTROL) != 0)
    return 0
  of WM_KEYDOWN:
    if appPromptOpen() and wParam == 0x56 and (GetKeyState(VK_CONTROL) and 0x8000) != 0:
      appPaste(clipboardText())         # Ctrl+V into the focused field
      return 0
    let k = case wParam
      of VK_ESCAPE: kEscape
      of VK_UP: kUp
      of VK_DOWN: kDown
      of VK_PRIOR: kPageUp
      of VK_NEXT: kPageDown
      of VK_HOME: kHome
      of VK_END: kEnd
      of VK_RETURN: kEnter
      of VK_F5: kF5
      of 0x53: kS
      of 0x47: kG
      of 0x48: kH
      else: kNone
    if k != kNone: appKey(k)
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    return 0
  of WM_DPICHANGED:
    gScale = float32(HIWORD(wParam)) / 96
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(h, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    gfxSetDpi()
    return 0
  of WM_TIMER:
    killTimer(int(wParam))
    appTimer(int(wParam))
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wParam, lParam)

var initThread: Thread[void]

proc main() =
  stage("main entered")
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))

  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(windowClass))
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.hIcon = LoadIconW(windowClass.hInstance, cast[LPCWSTR](1))      # resource id 1: echochamber.ico
  windowClass.hIconSm = windowClass.hIcon
  windowClass.lpszClassName = L"EchoChamberWnd"
  RegisterClassExW(addr windowClass)
  gHwnd = CreateWindowExW(0, windowClass.lpszClassName, L"EchoChamber", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1280, 820, 0, 0, windowClass.hInstance, nil)
  stage("window created")
  gScale = float32(GetDpiForWindow(gHwnd)) / 96
  SetWindowPos(gHwnd, 0, 0, 0, int32(1280 * gScale), int32(820 * gScale), SWP_NOMOVE or SWP_NOZORDER)
  appInit()                            # settings, then the worker: DB open + first load overlap with the rest of the startup
  if appGlassWanted(): appGlassApplied(setGlass(true))   # frosted glass (Windows 10/11); without it the window stays opaque
  refreshTheme()
  # DirectWrite (factory + text formats) is independent of the render target: do it on a helper thread while this
  # thread creates the Direct2D target.
  createThread(initThread, initFonts)
  d2dF = createD2DFactory()
  stage("d2d factory")

  var rect: RECT
  GetClientRect(gHwnd, addr rect)
  appResize(float32(rect.right) / gScale, float32(rect.bottom) / gScale)
  discard createTarget()
  stage("render target")
  joinThread(initThread)
  if d2dF == nil or dwF == nil:
    MessageBoxW(0, "Direct2D / DirectWrite are not available.", "EchoChamber", MB_ICONERROR)
    return
  ShowWindow(gHwnd, SW_SHOWNORMAL)
  UpdateWindow(gHwnd)
  stage("first paint done")

  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    TranslateMessage(addr message)
    DispatchMessageW(addr message)

main()
