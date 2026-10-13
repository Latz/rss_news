## NewsRiver (Windows) - the Win32 window around the shared application in ../common/src/app.nim.
## Direct2D/DirectWrite rendering (gfx.nim) on a plain Win32 window, GetMessage-driven (0% CPU when idle).
import winim/lean
import std/typedthreads
import d2d except rgb, rect
import uitypes, gfx, platform, app

# ---- OS bits winim lacks / we want late-bound ---------------------------------------------------
proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, sz: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc DwmExtendFrameIntoClientArea(h: HWND, m: ptr array[4, int32]): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc RtlGetVersion(p: ptr OSVERSIONINFOW): int32 {.stdcall, dynlib: "ntdll.dll", importc.}
proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForSystem(): UINT {.stdcall, dynlib: "user32.dll", importc.}

const WM_DPICHANGED = 0x02E0

var
  pendingHigh: uint16
  dwThread: Thread[void]

proc loword(l: LPARAM): int = int(cast[int16](uint16(l and 0xFFFF)))
proc hiword(l: LPARAM): int = int(cast[int16](uint16((l shr 16) and 0xFFFF)))

proc pasteClipboard(): string =
  if OpenClipboard(gHwnd) == 0: return
  let h = GetClipboardData(CF_UNICODETEXT)
  if h != 0:
    let p = cast[ptr UncheckedArray[uint16]](GlobalLock(h))
    if p != nil:
      var n = 0
      while p[n] != 0 and n < 2000: inc n
      var buf = newString(n * 3 + 1)
      let m = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](p), int32(n), buf.cstring, int32(buf.len), nil, nil)
      buf.setLen max(0, int(m))
      result = buf
      discard GlobalUnlock(h)
  discard CloseClipboard()

proc onChar(ch: uint16) =
  case ch
  of 22: appPaste(pasteClipboard())
  of 0xD800'u16 .. 0xDBFF'u16: pendingHigh = ch
  of 0xDC00'u16 .. 0xDFFF'u16:
    appChar(0x10000 + ((int(pendingHigh) - 0xD800) shl 10) + (int(ch) - 0xDC00))
    pendingHigh = 0
  else: appChar(int(ch))

proc keyOf(vk: int): Key =
  case vk
  of VK_F5: kF5
  of VK_DOWN: kDown
  of VK_UP: kUp
  of VK_RIGHT: kRight
  of VK_LEFT: kLeft
  of VK_HOME: kHome
  of VK_END: kEnd
  of VK_RETURN: kEnter
  else: kNone

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  let ui = uiMsgOf(msg)
  if ui[0]:
    appUiMsg(ui[1])
    return 0
  let sc = gScale
  case msg
  of WM_SIZE:
    if hasTarget() and wp != SIZE_MINIMIZED:
      gfxResize(loword(lp), hiword(lp))
      appResize(float32(loword(lp)) / sc, float32(hiword(lp)) / sc)
    return 0
  of WM_DPICHANGED:
    gScale = float32(loword(wp)) / 96
    if hasTarget(): gfxSetDpi()
    let r = cast[ptr RECT](lp)
    SetWindowPos(h, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    needsRender = true
    return 0
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(h, addr ps)
    appRender()
    discard EndPaint(h, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_GETMINMAXINFO:
    let mm = cast[ptr MINMAXINFO](lp)
    mm.ptMinTrackSize.x = int32(640 * sc)
    mm.ptMinTrackSize.y = int32(420 * sc)
    return 0
  of WM_MOUSEMOVE:
    var tme = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: h)
    TrackMouseEvent(addr tme)
    appMouseMove(float32(loword(lp)) / sc, float32(hiword(lp)) / sc)
    return 0
  of WM_MOUSELEAVE:
    appMouseLeave()
    return 0
  of WM_LBUTTONDOWN:
    SetCapture(h)
    appMouseDown(float32(loword(lp)) / sc, float32(hiword(lp)) / sc)
    return 0
  of WM_LBUTTONDBLCLK:
    appDoubleClick(float32(loword(lp)) / sc, float32(hiword(lp)) / sc)
    return 0
  of WM_LBUTTONUP:
    if GetCapture() == h: ReleaseCapture()
    appMouseUp(float32(loword(lp)) / sc, float32(hiword(lp)) / sc, (GetKeyState(VK_CONTROL) and 0x8000) != 0)
    return 0
  of WM_MOUSEWHEEL:
    appWheel(hiword(wp), (loword(wp) and MK_SHIFT) != 0)
    return 0
  of WM_MOUSEHWHEEL:
    appWheel(-hiword(wp), true)
    return 0
  of WM_CHAR:
    onChar(uint16(wp and 0xFFFF))
    return 0
  of WM_KEYDOWN:
    appKey(keyOf(int(wp)))
    return 0
  of WM_SETCURSOR:
    if loword(lp) == HTCLIENT:
      let id =
        case appCursor()
        of cuHand: IDC_HAND
        of cuResize: IDC_SIZEWE
        of cuArrow: IDC_ARROW
      SetCursor(LoadCursorW(0, id))
      return 1
  of WM_TIMER:
    appTimer(int(wp))
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc main() =
  createThread(dwThread, initFonts)
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))   # per-monitor v2
  gScale = float32(GetDpiForSystem()) / 96

  appInit()

  var ver: OSVERSIONINFOW
  ver.dwOSVersionInfoSize = DWORD(sizeof(ver))
  discard RtlGetVersion(addr ver)
  gMica = ver.dwBuildNumber >= 22621     # DWMWA_SYSTEMBACKDROP_TYPE exists from Win11 22H2
  mica = gMica

  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"NewsRiverWnd"
  RegisterClassExW(addr wc)
  gHwnd = CreateWindowExW(0, L"NewsRiverWnd", L"NewsRiver", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, int32(1500 * gScale), int32(900 * gScale), 0, 0, wc.hInstance, nil)

  var dark: DWORD = 1
  discard DwmSetWindowAttribute(gHwnd, 20, addr dark, 4)          # immersive dark title bar
  if gMica:
    var backdrop: DWORD = 2                                       # DWMSBT_MAINWINDOW (Mica)
    discard DwmSetWindowAttribute(gHwnd, 38, addr backdrop, 4)
    var m = [-1'i32, -1, -1, -1]
    discard DwmExtendFrameIntoClientArea(gHwnd, addr m)

  d2dF = createD2DFactory()
  let target = if d2dF != nil: createTarget() else: (false, 0'f32, 0'f32)
  joinThread(dwThread)
  if not target.ok or dwF == nil or fonts[fnHead] == nil:
    MessageBoxW(0, L"Direct2D / DirectWrite could not be initialised.", L"NewsRiver", MB_ICONERROR)
    return
  appResize(target.w, target.h)

  ShowWindow(gHwnd, SW_SHOW)
  UpdateWindow(gHwnd)                 # first frame (empty columns, "Loading...")
  appShown()

  var msg: MSG
  while true:
    if needsRender or animating:
      while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
        if msg.message == WM_QUIT: return
        TranslateMessage(addr msg)
        DispatchMessageW(addr msg)
      appAnimate()
      appRender()      # EndDraw presents on vsync, which paces the animation loop
    else:
      if GetMessageW(addr msg, 0, 0, 0) <= 0: return
      TranslateMessage(addr msg)
      DispatchMessageW(addr msg)
      appEventDone()

main()
