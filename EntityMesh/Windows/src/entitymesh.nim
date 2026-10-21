## EntityMesh (Windows) - Win32 window and Direct2D target around the shared application in
## ../../common/src/entitymesh/app.nim. Message driven: while the layout is moving every frame asks for the next one
## (platform.requestRedraw -> WM_PAINT), once it has settled nothing is invalidated and the process waits in GetMessage
## (0% CPU).
import winim/lean
import winsys
import entitymesh/[uitypes, platform, gfx, app, trace]

proc SetProcessDpiAwarenessContext(c: HANDLE): WINBOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetDpiForWindow(h: HWND): UINT {.stdcall, dynlib: "user32.dll", importc.}

const WM_DPICHANGED = 0x02E0

var tracking = false

proc loInt(v: uint64): int = int(cast[int16](uint16(v and 0xFFFF'u64)))
proc hiInt(v: uint64): int = int(cast[int16](uint16((v shr 16) and 0xFFFF'u64)))

proc refreshTheme() =
  appSetDark(systemUsesDark())                            # the system's choice; app.nim decides what is in effect

proc dip(lp: LPARAM): (float32, float32) =
  (float32(loInt(cast[uint64](lp))) / gScale, float32(hiInt(cast[uint64](lp))) / gScale)

proc keyOf(vk: int): Key =
  case vk
  of 0x31 .. 0x36: Key(ord(kType1) + vk - 0x31)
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

proc wndProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  if gHwnd == 0: gHwnd = h                                # messages arrive during CreateWindowEx already
  case msg
  of WM_PAINT:
    ValidateRect(h, nil)                                  # first: the frame may ask for the next one
    appRender()
    return 0
  of WM_ERASEBKGND: return 1
  of WM_SIZE:
    let w = int(LOWORD(lp))
    let hh = int(HIWORD(lp))
    if w > 0 and hh > 0:                                  # not minimised
      gfxResize(w, hh)
      appResize(float32(w) / gScale, float32(hh) / gScale)
    return 0
  of WM_NEW_DATA:
    appUiMsg()
    return 0
  of WM_TIMER:
    killTimer(int(wp))
    appTimer(int(wp))
    return 0
  of WM_SETCURSOR:
    if loInt(cast[uint64](lp)) == HTCLIENT:                 # over the window content: the arrow or the hand
      discard SetCursor(LoadCursorW(0, if gHand: IDC_HAND else: IDC_ARROW))
      return 1
  of WM_MOUSEMOVE:
    let (x, y) = dip(lp)
    if not tracking:
      trackMouseLeave(h)
      tracking = true
    appMouseMove(x, y, (wp and MK_LBUTTON) != 0)
    return 0
  of WM_MOUSELEAVE:
    tracking = false
    appMouseLeave()
    return 0
  of WM_LBUTTONDOWN:
    SetFocus(h)
    SetCapture(h)
    let (x, y) = dip(lp)
    appMouseDown(x, y)
    return 0
  of WM_LBUTTONUP:
    ReleaseCapture()
    let (x, y) = dip(lp)
    appMouseUp(x, y, (int(uint64(wp)) and 8) != 0)            # MK_CONTROL = 8: Ctrl+click searches a chain
    return 0
  of WM_LBUTTONDBLCLK:
    let (x, y) = dip(lp)
    appDblClick(x, y)
    return 0
  of WM_MOUSEWHEEL:
    var pt = POINT(x: int32(loInt(cast[uint64](lp))), y: int32(hiInt(cast[uint64](lp))))
    ScreenToClient(h, addr pt)
    let wheelDelta = hiInt(uint64(wp))
    let keyState = int(uint64(wp) and 0xFFFF'u64)            # MK_CONTROL = 8
    appWheel(float32(wheelDelta) / 120, float32(pt.x) / gScale, float32(pt.y) / gScale, (keyState and 8) != 0)
    return 0
  of WM_CHAR:
    appChar(int(wp))
    return 0
  of WM_KEYDOWN:
    appKey(keyOf(int(wp)))
    return 0
  of WM_SYSKEYDOWN:                                         # Alt+Left: back
    if int(wp) == VK_LEFT:
      goBack()
      return 0
  of WM_XBUTTONUP:                                          # the "back" button of the mouse
    if HIWORD(wp) == XBUTTON1:
      goBack()
    return 1
  of WM_ACTIVATE:
    if LOWORD(wp) != WA_INACTIVE:
      gfxResume()
      appActivate()
    return 0
  of WM_SETTINGCHANGE:
    refreshTheme()
    return 0
  of WM_DPICHANGED:
    gScale = float32(HIWORD(wp)) / 96
    let rc = cast[ptr RECT](lp)
    SetWindowPos(h, 0, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top, SWP_NOZORDER or SWP_NOACTIVATE)
    gfxSetDpi()
    requestRedraw()
    return 0
  of WM_DESTROY:
    appShutdown()
    PostQuitMessage(0)
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc GetDpiForSystem(): UINT {.stdcall, dynlib: "user32", importc.}

proc main() =
  stage("main entered")
  discard SetProcessDpiAwarenessContext(cast[HANDLE](-4))
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = L"EntityMeshWnd"
  RegisterClassExW(addr wc)
  let sysScale = float32(GetDpiForSystem()) / 96              # created at the final size: a SetWindowPos afterwards costs ~45 ms
  gHwnd = CreateWindowExW(WS_EX_NOREDIRECTIONBITMAP, wc.lpszClassName, L"EntityMesh", WS_OVERLAPPEDWINDOW,
    CW_USEDEFAULT, CW_USEDEFAULT, int32(1360 * sysScale), int32(860 * sysScale), 0, 0, wc.hInstance, nil)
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
  var rc: RECT
  GetClientRect(gHwnd, addr rc)
  gfxResize(int(rc.right), int(rc.bottom))
  appResize(float32(rc.right) / gScale, float32(rc.bottom) / gScale)
  discard createTarget()
  stage("render target")
  ShowWindow(gHwnd, SW_SHOWNORMAL)
  UpdateWindow(gHwnd)
  stage("first paint done")

  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    TranslateMessage(addr m)
    DispatchMessageW(addr m)

main()
