## Small Windows system queries shared by the programs.

import winim/lean

proc systemUsesDark*(): bool =
  ## Windows Settings > Personalization > Colors > "Choose your default app
  ## mode": true when apps should use the dark theme.
  var flag, size: DWORD = 4
  RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
               "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr flag, addr size) == 0 and flag == 0

const
  WmFetchDone* = 0x8001   # WM_APP + 1 (a literal, so it also works as a `case` label on a UINT message)
    ## Posted to a program's main window when a background feed fetch has results.

proc wakeWindow*(context: int) {.nimcall, gcsafe.} =
  ## Tells the window whose handle is `context` that a fetch has finished
  ## (posts WmFetchDone). Has the shape of feedcore's NotifyProc, so it is
  ## passed to `fetchAllAsync(.., wakeWindow, int(hwnd))` directly; it runs on
  ## the fetch thread, which is why it only posts a message.
  discard PostMessageW(HWND(context), UINT(WmFetchDone), 0, 0)

proc setWindowTopmost*(hwnd: HWND, on: bool) =
  ## Keeps the window above all non-topmost windows (or releases it again),
  ## without moving, resizing or activating it.
  discard SetWindowPos(hwnd, if on: HWND_TOPMOST else: HWND_NOTOPMOST, 0, 0, 0, 0,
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
  ## CS_HREDRAW or CS_VREDRAW; `icon` gives it the default application icon.
  ## False when registration fails (e.g. the class already exists, which
  ## callers that open several windows of one class can ignore).
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.style = style
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hbrBackground = background
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  if icon: windowClass.hIcon = LoadIconW(0, IDI_APPLICATION)
  let className = +$name
  windowClass.lpszClassName = className
  RegisterClassExW(addr windowClass) != 0
