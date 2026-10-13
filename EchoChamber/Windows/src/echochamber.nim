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

proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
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
  let f = open(getTempDir() / "echochamber_trace.txt", fmAppend)
  f.writeLine($(int((t1 - t0) div 10000)) & " ms  " & name)
  f.close()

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
  let p = cast[PWCHAR](GlobalLock(h))
  if p == nil: return
  result = $p
  GlobalUnlock(h)

proc dip(lp: LPARAM): (float32, float32) =
  (float32(GET_X_LPARAM(lp)) / gScale, float32(GET_Y_LPARAM(lp)) / gScale)

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  if traceOn and msg != WM_NCHITTEST and msg != WM_SETCURSOR: stage("msg 0x" & toHex(int(msg), 4))
  let (isUi, ev) = uiMsgOf(msg)
  if isUi:
    appUiMsg(ev)
    return 0
  case msg
  of WM_PAINT:
    appRender()
    ValidateRect(h, nil)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    if wp != SIZE_MINIMIZED:
      gfxResize(int(LOWORD(lp)), int(HIWORD(lp)))
      appResize(float32(LOWORD(lp)) / gScale, float32(HIWORD(lp)) / gScale)
      requestRedraw()
    return 0
  of WM_CHAR:
    if wp == 8: appKey(kBackspace)
    else: appChar(int(wp))
    return 0
  of WM_MOUSEMOVE:
    let (x, y) = dip(lp)
    if not tracking:
      trackMouseLeave(h); tracking = true
    appMouseMove(x, y)
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    appMouseLeave()
    return 0
  of WM_SETCURSOR:
    if int(LOWORD(lp)) == HTCLIENT:
      SetCursor(LoadCursorW(0, if appCursor() == cuHand: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_LBUTTONDOWN:
    let (x, y) = dip(lp)
    appMouseDown(x, y)
    return 0
  of WM_RBUTTONUP:
    appRightUp()
    return 0
  of WM_MOUSEWHEEL:
    appWheel(float32(GET_WHEEL_DELTA_WPARAM(wp)) / 120, (GET_KEYSTATE_WPARAM(wp) and MK_CONTROL) != 0)
    return 0
  of WM_KEYDOWN:
    if appPromptOpen() and wp == 0x56 and (GetKeyState(VK_CONTROL) and 0x8000) != 0:
      appPaste(clipboardText())         # Ctrl+V into the focused field
      return 0
    let k = case wp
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
    gScale = float32(HIWORD(wp)) / 96
    let rc = cast[ptr RECT](lp)
    SetWindowPos(h, 0, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER or SWP_NOACTIVATE)
    gfxSetDpi()
    return 0
  of WM_TIMER:
    killTimer(int(wp))
    appTimer(int(wp))
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

var initThread: Thread[void]

proc main() =
  stage("main entered")
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))

  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hIcon = LoadIconW(wc.hInstance, cast[LPCWSTR](1))      # resource id 1: echochamber.ico
  wc.hIconSm = wc.hIcon
  wc.lpszClassName = L"EchoChamberWnd"
  RegisterClassExW(addr wc)
  gHwnd = CreateWindowExW(0, wc.lpszClassName, L"EchoChamber", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, 1280, 820, 0, 0, wc.hInstance, nil)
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

  var rc: RECT
  GetClientRect(gHwnd, addr rc)
  appResize(float32(rc.right) / gScale, float32(rc.bottom) / gScale)
  discard createTarget()
  stage("render target")
  joinThread(initThread)
  if d2dF == nil or dwF == nil:
    MessageBoxW(0, "Direct2D / DirectWrite are not available.", "EchoChamber", MB_ICONERROR)
    return
  ShowWindow(gHwnd, SW_SHOWNORMAL)
  UpdateWindow(gHwnd)
  stage("first paint done")

  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessageW(addr m)

main()
