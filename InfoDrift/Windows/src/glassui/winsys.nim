## Small Windows system queries shared by the programs.

import winim/lean

proc systemUsesDark*(): bool =
  ## Windows Settings > Personalization > Colors > "Choose your default app
  ## mode": true when apps should use the dark theme. Light when the value
  ## cannot be read (e.g. a Windows version without the setting).
  var flag: DWORD = 4
  var size: DWORD = 4
  let status = RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                            "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr flag, addr size)
  status == ERROR_SUCCESS and flag == 0

const
  ## Posted to a program's main window when a background feed fetch has results.
  ## A literal (WM_APP + 1, asserted below) so it also works as a `case` label
  ## on a UINT message.
  WmFetchDone* = 0x8001

static: doAssert WmFetchDone == WM_APP + 1

proc wakeWindow*(context: int) {.nimcall, gcsafe.} =
  ## Tells the window whose handle is `context` that a fetch has finished
  ## (posts WmFetchDone). Has the shape of feedcore's NotifyProc, so it is
  ## passed to `fetchAllAsync(.., wakeWindow, int(hwnd))` directly; it runs on
  ## the fetch thread, which is why it only posts a message. A failed post
  ## (window already destroyed) is ignored: nobody is left to refresh.
  discard PostMessageW(HWND(context), UINT(WmFetchDone), 0, 0)

proc setWindowTopmost*(hwnd: HWND, topmost: bool) =
  ## Keeps the window above all non-topmost windows (or releases it again),
  ## without moving, resizing or activating it.
  discard SetWindowPos(hwnd, if topmost: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
                       SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc trackMouseLeave*(hwnd: HWND) =
  ## Asks Windows to send WM_MOUSELEAVE once the cursor leaves the window
  ## (one-shot: call again after each WM_MOUSELEAVE / from WM_MOUSEMOVE).
  var request = TTRACKMOUSEEVENT(cbSize: DWORD(sizeof(TTRACKMOUSEEVENT)), dwFlags: TME_LEAVE, hwndTrack: hwnd)
  discard TrackMouseEvent(addr request)

proc workAreaOf*(hwnd: HWND, area: var RECT): bool =
  ## The work area (screen minus taskbar) of the monitor nearest to the window.
  ## False, leaving `area` alone, when Windows cannot say.
  var info = MONITORINFO(cbSize: DWORD(sizeof(MONITORINFO)))
  if GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), addr info) == 0: return false
  area = info.rcWork
  true

proc registerWindowClass*(name: string, wndProc: WNDPROC, style: UINT = 0,
                          background: HBRUSH = 0, icon = false): bool =
  ## Registers a window class with the arrow cursor. `style` is e.g.
  ## CS_HREDRAW or CS_VREDRAW; `icon` gives it the default application icon
  ## (large and small). With the default `background` of 0 Windows does not
  ## erase the client area, so the window procedure must paint all of it.
  ## True when the class is usable: newly registered, or already registered
  ## (callers that open several windows of one class need no special case).
  ## False on a real failure; see GetLastError.
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = style
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)   # the EXE; not for use from a DLL
  windowClass.hbrBackground = background
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  if icon:
    windowClass.hIcon = LoadIconW(0, IDI_APPLICATION)
    windowClass.hIconSm = windowClass.hIcon
  let className = +$name   # Windows copies the name during registration
  windowClass.lpszClassName = className
  if RegisterClassExW(addr windowClass) != 0: return true
  GetLastError() == ERROR_CLASS_ALREADY_EXISTS
