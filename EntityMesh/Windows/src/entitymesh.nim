## EntityMesh (Windows) - Win32 window and Direct2D target around the shared application in
## ../../common/src/entitymesh/app.nim. Message driven: while the layout is moving every frame asks for the next one
## (platform.requestRedraw -> WM_PAINT), once it has settled nothing is invalidated and the process waits in GetMessage
## (0% CPU).
import winim/lean
import winsys
import entitymesh/[uitypes, platform, gfx, app, trace]

proc SetProcessDpiAwarenessContext(context: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const WM_DPICHANGED = 0x02E0

var tracking = false

proc loInt(value: uint64): int = int(cast[int16](uint16(value and 0xFFFF'u64)))
proc hiInt(value: uint64): int = int(cast[int16](uint16((value shr 16) and 0xFFFF'u64)))

proc refreshTheme() =
  appSetDark(systemUsesDark())                            # the system's choice; app.nim decides what is in effect

proc dip(lParam: LPARAM): (float32, float32) =
  (float32(loInt(cast[uint64](lParam))) / gScale, float32(hiInt(cast[uint64](lParam))) / gScale)

proc keyOf(virtualKey: int): Key =
  case virtualKey
  of 0x31 .. 0x36: Key(ord(kType1) + virtualKey - 0x31)
  of VK_HOME: kHome
  of VK_SPACE: kSpace
  of 0x52: kR                                             # R
  of VK_F5: kF5
  of 0x4E: kN                                             # N
  of 0x47: kG                                             # G
  of 0x43: kC                                             # C
  of VK_F1, 0x48: kHelp                                   # F1, H
  of 0x54: kT                                             # T
  of 0x56: kV                                             # V
  of 0x4B: kK                                             # K
  of 0x44: kD                                             # D
  of 0x4C: kL                                             # L
  of 0x45: kE                                             # E
  of 0x4D: kM                                             # M
  of 0x41: kA                                             # A
  of 0x57: kW                                             # W
  of VK_UP: kUp
  of VK_DOWN: kDown
  of VK_PRIOR: kPgUp
  of VK_NEXT: kPgDn
  of VK_BACK: kBackspace
  of VK_RETURN: kEnter
  of VK_ESCAPE: kEscape
  of VK_ADD, VK_OEM_PLUS: kPlus
  of VK_SUBTRACT, VK_OEM_MINUS: kMinus
  else: kNone

proc wndProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if gHwnd == 0: gHwnd = h                                # messages arrive during CreateWindowEx already
  case msg
  of WM_PAINT:
    ValidateRect(h, nil)                                  # first: the frame may ask for the next one
    appRender()
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    let w = int(LOWORD(lParam))
    let high = int(HIWORD(lParam))
    if w > 0 and high > 0:                                  # not minimised
      gfxResize(w, high)
      appResize(float32(w) / gScale, float32(high) / gScale)
    return 0
  of WM_NEW_DATA:
    appUiMsg()
    return 0
  of WM_TIMER:
    killTimer(int(wParam))
    appTimer(int(wParam))
    return 0
  of WM_SETCURSOR:
    if loInt(cast[uint64](lParam)) == HTCLIENT:                 # over the window content: the arrow or the hand
      discard SetCursor(LoadCursorW(0, if gHand: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_MOUSEMOVE:
    let (x, y) = dip(lParam)
    if not tracking:
      trackMouseLeave(h)
      tracking = true
    appMouseMove(x, y, (wParam and MK_LBUTTON) != 0)
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    appMouseLeave()
    return 0
  of WM_LBUTTONDOWN:
    SetFocus(h)
    SetCapture(h)
    let (x, y) = dip(lParam)
    appMouseDown(x, y)
    return 0
  of WM_LBUTTONUP:
    ReleaseCapture()
    let (x, y) = dip(lParam)
    appMouseUp(x, y, (int(uint64(wParam)) and 8) != 0)            # MK_CONTROL = 8: Ctrl+click searches a chain
    return 0
  of WM_LBUTTONDBLCLK:
    let (x, y) = dip(lParam)
    appDblClick(x, y)
    return 0
  of WM_MOUSEWHEEL:
    var point = POINT(x: int32(loInt(cast[uint64](lParam))), y: int32(hiInt(cast[uint64](lParam))))
    ScreenToClient(h, addr point)
    let wheelDelta = hiInt(uint64(wParam))
    let keyState = int(uint64(wParam) and 0xFFFF'u64)            # MK_CONTROL = 8
    appWheel(float32(wheelDelta) / 120, float32(point.x) / gScale, float32(point.y) / gScale, (keyState and 8) != 0)
    return 0
  of WM_CHAR:
    appChar(int(wParam))
    return 0
  of WM_KEYDOWN:
    appKey(keyOf(int(wParam)))
    return 0
  of WM_SYSKEYDOWN:                                         # Alt+Left: back
    if int(wParam) == VK_LEFT:
      goBack()
      return 0
  of WM_XBUTTONUP:                                          # the "back" button of the mouse
    if HIWORD(wParam) == XBUTTON1:
      goBack()
    return 1
  of WM_ACTIVATE:
    if LOWORD(wParam) != WA_INACTIVE:
      gfxResume()
      appActivate()
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    return 0
  of WM_DPICHANGED:
    gScale = float32(HIWORD(wParam)) / 96
    let rect = cast[ptr RECT](lParam)
    SetWindowPos(h, 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOZORDER or SWP_NOACTIVATE)
    gfxSetDpi()
    requestRedraw()
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wParam, lParam)

proc GetDpiForSystem(): UINT {.stdcall, dynlib: "user32", importc.}

proc main() =
  stage("main entered")
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(windowClass))
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.lpszClassName = L"EntityMeshWnd"
  RegisterClassExW(addr windowClass)
  let sysScale = float32(GetDpiForSystem()) / 96              # created at the final size: a SetWindowPos afterwards costs ~45 ms
  gHwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, windowClass.lpszClassName, L"EntityMesh", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, int32(1360 * sysScale), int32(860 * sysScale), 0, 0, windowClass.hInstance, nil)
  stage("window created")
  gScale = float32(GetDpiForWindow(gHwnd)) / 96
  if gScale != sysScale:                                    # the monitor has another scale than the system
    SetWindowPos(gHwnd, 0, 0, 0, int32(1360 * gScale), int32(860 * gScale), SWP_NOMOVE or SWP_NOZORDER)
  refreshTheme()
  appInit()                                                 # opening the database overlaps with the graphics setup
  stage("app init")
  if not gfxInit():
    MessageBoxW(0, "DirectWrite is not available.", "EntityMesh", MB_ICONERROR)
    return
  stage("fonts")
  var rect: RECT
  GetClientRect(gHwnd, addr rect)
  gfxResize(int(rect.right), int(rect.bottom))
  appResize(float32(rect.right) / gScale, float32(rect.bottom) / gScale)
  discard createTarget()
  stage("render target")
  ShowWindow(gHwnd, SW_SHOWNORMAL)
  UpdateWindow(gHwnd)
  stage("first paint done")

  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    TranslateMessage(addr message)
    DispatchMessageW(addr message)

main()
