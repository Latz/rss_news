## "Close to tray": hides the main window and shows an icon in the notification area (Shell_NotifyIconW); a left click
## brings the window back, the right-click menu offers "Open" and "Quit". The callbacks go to a hidden message-only
## window of its own, so the glass dialog's window procedure stays untouched. The icon is drawn at start (no resources).
import std/math
import winim/lean
import winshell

const
  WmTray = WM_APP + 7
  TrayId = 1.UINT
  MenuOpen = 1
  MenuQuit = 2
  ClassName = "Reader2Tray"

var
  messageWindow: HWND
  mainWindow: HWND         # the window hidden in the tray, 0 = none
  quitAction: proc ()
  icon: HICON

proc makeIcon(): HICON =
  ## The RSS sign in reader2's orange: a dot in the lower left corner and two quarter rings around it.
  const n = 32
  var px: array[n * n, uint32]
  for y in 0 ..< n:
    for x in 0 ..< n:
      let dx = x.float - 6.5
      let dy = 25.5 - y.float
      let radius = sqrt(dx * dx + dy * dy)
      var coverage = clamp(4.0 - radius, 0.0, 1.0)                        # the dot
      if dx >= -1 and dy >= -1:                                            # the rings, upper right quarter only
        for (inner, outer) in [(10.0, 14.5), (19.0, 23.5)]:
          coverage = max(coverage, clamp(min(radius - inner, outer - radius) + 0.5, 0.0, 1.0))
      if coverage <= 0: continue
      let alpha = uint32(coverage * 255)
      # premultiplied 0xFF8C42
      px[y * n + x] = (alpha shl 24) or (uint32(255 * coverage) shl 16) or (uint32(0x8C.float * coverage) shl 8) or
                      uint32(0x42.float * coverage)
  let color = CreateBitmap(n, n, 1, 32, addr px[0])
  let mask = CreateBitmap(n, n, 1, 1, nil)
  var info = ICONINFO(fIcon: TRUE, hbmMask: mask, hbmColor: color)
  result = CreateIconIndirect(addr info)
  discard DeleteObject(color)
  discard DeleteObject(mask)

proc notifyData(): NOTIFYICONDATAW =
  result.cbSize = DWORD(sizeof(NOTIFYICONDATAW))
  result.hWnd = messageWindow
  result.uID = TrayId

proc removeTrayIcon*() =
  ## Takes the icon away (also when the program ends while hidden).
  if mainWindow == 0: return
  var nid = notifyData()
  discard Shell_NotifyIconW(NIM_DELETE, addr nid)
  mainWindow = 0

proc restoreFromTray*() =
  if mainWindow == 0: return
  let window = mainWindow
  removeTrayIcon()
  discard ShowWindow(window, SW_SHOW)
  discard SetForegroundWindow(window)
  discard InvalidateRect(window, nil, FALSE)

proc showMenu() =
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, MenuOpen, newWideCString("Open reader2"))
  discard AppendMenuW(menu, MF_SEPARATOR, 0, nil)
  discard AppendMenuW(menu, MF_STRING, MenuQuit, newWideCString("Quit"))
  var at: POINT
  discard GetCursorPos(addr at)
  discard SetForegroundWindow(messageWindow)   # else the menu does not close when clicking elsewhere
  let chosen = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, at.x, at.y, 0, messageWindow, nil).int
  discard DestroyMenu(menu)
  case chosen
  of MenuOpen: restoreFromTray()
  of MenuQuit:
    removeTrayIcon()
    if quitAction != nil: quitAction()
  else: discard

proc trayProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if msg == WmTray:
    case UINT(lParam)
    of WM_LBUTTONUP, WM_LBUTTONDBLCLK: restoreFromTray()
    of WM_RBUTTONUP: showMenu()
    else: discard
    return 0
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc hideToTray*(window: HWND, tooltip: string, onQuit: proc ()) =
  ## Hides `window` and shows the tray icon; "Quit" in its menu calls `onQuit` (the icon is gone by then).
  if messageWindow == 0:
    var wc = WNDCLASSEXW(cbSize: UINT(sizeof(WNDCLASSEXW)), lpfnWndProc: trayProc, hInstance: GetModuleHandleW(nil),
                         lpszClassName: newWideCString(ClassName))
    discard RegisterClassExW(addr wc)
    messageWindow = CreateWindowExW(0, newWideCString(ClassName), newWideCString(""), 0, 0, 0, 0, 0,
                                    HWND_MESSAGE, 0, GetModuleHandleW(nil), nil)
    icon = makeIcon()
  quitAction = onQuit
  var nid = notifyData()
  nid.uFlags = NIF_ICON or NIF_TIP or NIF_MESSAGE
  nid.uCallbackMessage = WmTray
  nid.hIcon = icon
  let tip = newWideCString(tooltip)
  for i in 0 ..< min(tooltip.len, nid.szTip.len - 1):
    # nimqc:ignore(sink/cast) reason="same size: UTF-16 unit as a number"
    let unit = cast[uint16](tip[i])
    if unit == 0: break
    nid.szTip[i] = WCHAR(unit)
  if Shell_NotifyIconW(NIM_ADD, addr nid) == 0: return   # no notification area: keep the window as it is
  mainWindow = window
  discard ShowWindow(window, SW_HIDE)
