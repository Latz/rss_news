## System tray icon and shared popup menu (used both from the tray and from
## the ticker's hamburger overlay). Shell_NotifyIcon with a programmatically
## generated 16x16 icon.

import winim

const
  WM_TRAYICON*  = WM_APP + 0
  IDM_REFRESH*  = 1001
  IDM_ONTOP*    = 1002
  IDM_SAVEPOS*  = 1003
  IDM_SETTINGS* = 1004
  IDM_DEBUG*    = 1005
  IDM_QUIT*     = 1006

var gTrayNid: NOTIFYICONDATAW
var gTrayMenu: HMENU

proc makeTrayHIcon(): HICON =
  ## Draws a 16x16 dark-blue square with a white "T" and returns an HICON.
  let hdc    = GetDC(0)
  let memDC  = CreateCompatibleDC(hdc)
  let bmp    = CreateCompatibleBitmap(hdc, 16, 16)
  let oldBmp = SelectObject(memDC, bmp)

  let bgBrush = CreateSolidBrush(RGB(20, 40, 80))
  var rc: RECT = RECT(left: 0, top: 0, right: 16, bottom: 16)
  FillRect(memDC, addr rc, bgBrush)
  discard DeleteObject(bgBrush)

  let font = CreateFontW(-11, 0, 0, 0, FW_BOLD, 0, 0, 0,
                          DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                          CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                          DEFAULT_PITCH or FF_DONTCARE,
                          "Segoe UI")
  let oldFont = SelectObject(memDC, font)
  discard SetBkMode(memDC, TRANSPARENT)
  discard SetTextColor(memDC, RGB(200, 230, 255))
  var tr: RECT = RECT(left: 0, top: 1, right: 16, bottom: 15)
  discard DrawTextW(memDC, "T", 1, addr tr, DT_CENTER or DT_VCENTER or DT_SINGLELINE)
  discard SelectObject(memDC, oldFont)
  discard DeleteObject(font)

  # Monochrome mask: all zeros = fully opaque
  let maskBmp = CreateBitmap(16, 16, 1, 1, nil)
  var ii = ICONINFO(fIcon: TRUE, hbmMask: maskBmp, hbmColor: bmp)
  result = CreateIconIndirect(addr ii)

  discard SelectObject(memDC, oldBmp)
  discard DeleteDC(memDC)
  discard ReleaseDC(0, hdc)
  discard DeleteObject(maskBmp)
  discard DeleteObject(bmp)

proc addTrayIcon*(hwnd: HWND) =
  let icon = makeTrayHIcon()
  gTrayNid = NOTIFYICONDATAW(
    cbSize:           DWORD(sizeof(NOTIFYICONDATAW)),
    hWnd:             hwnd,
    uID:              1,
    uFlags:           NIF_ICON or NIF_MESSAGE or NIF_TIP,
    uCallbackMessage: UINT(WM_TRAYICON),
    hIcon:            icon,
  )
  let tip = "DesktopTicker"
  for i, c in tip:
    gTrayNid.szTip[i] = WCHAR(c.ord)
  discard Shell_NotifyIconW(NIM_ADD, addr gTrayNid)

proc removeTrayIcon*() =
  discard Shell_NotifyIconW(NIM_DELETE, addr gTrayNid)

proc buildTrayMenu*(alwaysOnTop: bool): HMENU =
  if gTrayMenu != 0:
    discard DestroyMenu(gTrayMenu)
  gTrayMenu = CreatePopupMenu()
  discard AppendMenuW(gTrayMenu, MF_STRING,    UINT_PTR(IDM_REFRESH),  "Refresh Now")
  let topFlag = UINT(if alwaysOnTop: MF_STRING or MF_CHECKED else: MF_STRING)
  discard AppendMenuW(gTrayMenu, topFlag,       UINT_PTR(IDM_ONTOP),    "Always on Top")
  discard AppendMenuW(gTrayMenu, MF_STRING,    UINT_PTR(IDM_SAVEPOS),  "Save Position")
  discard AppendMenuW(gTrayMenu, MF_STRING,    UINT_PTR(IDM_SETTINGS), "Settings...")
  discard AppendMenuW(gTrayMenu, MF_SEPARATOR, 0, "")
  discard AppendMenuW(gTrayMenu, MF_STRING,    UINT_PTR(IDM_DEBUG),    "Debug...")
  discard AppendMenuW(gTrayMenu, MF_STRING,    UINT_PTR(IDM_QUIT),     "Quit")
  gTrayMenu

proc showTrayMenu*(hwnd: HWND, x, y: int32, alwaysOnTop: bool) =
  let menu = buildTrayMenu(alwaysOnTop)
  discard SetForegroundWindow(hwnd)
  discard TrackPopupMenu(menu, TPM_RIGHTBUTTON or TPM_BOTTOMALIGN,
                          x, y, 0, hwnd, nil)
  discard PostMessageW(hwnd, WM_NULL, 0, 0)
