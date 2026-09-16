## Popup menu shown from the ticker's hamburger overlay.

import winim/lean
import ../tickerwindow

const
  IDM_REFRESH*  = 1001
  IDM_ONTOP*    = 1002
  IDM_SAVEPOS*  = 1003
  IDM_SETTINGS* = 1004
  IDM_DEBUG*    = 1005
  IDM_QUIT*     = 1006

  TPM_TOPMOST   = 0x0800'i32 # not exported by winim's TrackPopupMenu flags

var gPopupMenu: HMENU

proc buildPopupMenu*(alwaysOnTop: bool): HMENU =
  if gPopupMenu != 0:
    discard DestroyMenu(gPopupMenu)
  gPopupMenu = CreatePopupMenu()
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_REFRESH),  "Refresh Now")
  let topFlag = UINT(if alwaysOnTop: MF_STRING or MF_CHECKED else: MF_STRING)
  discard AppendMenuW(gPopupMenu, topFlag,       UINT_PTR(IDM_ONTOP),    "Always on Top")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_SAVEPOS),  "Save Position")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_SETTINGS), "Settings...")
  discard AppendMenuW(gPopupMenu, MF_SEPARATOR, 0, "")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_DEBUG),    "Debug...")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_QUIT),     "Quit")
  gPopupMenu

proc showPopupMenu*(hwnd: HWND, x, y: int32, alwaysOnTop: bool) =
  let menu = buildPopupMenu(alwaysOnTop)
  let fgOk = SetForegroundWindow(hwnd) != 0
  diagLog("showPopupMenu: x=" & $x & " y=" & $y & " SetForegroundWindow->" & $fgOk &
          " GetForegroundWindow=" & $GetForegroundWindow() & " hwnd=" & $hwnd)
  # TPM_TOPMOST: the ticker window is WS_EX_TOPMOST by default (Always on
  # Top), and a plain TrackPopupMenu popup isn't placed in that z-band on
  # its own -- without this flag the menu opens invisibly behind it.
  let cmd = TrackPopupMenu(menu, TPM_RIGHTBUTTON or TPM_BOTTOMALIGN or TPM_TOPMOST,
                            x, y, 0, hwnd, nil)
  diagLog("showPopupMenu: TrackPopupMenu returned " & $cmd &
          " GetLastError=" & $GetLastError())
  discard PostMessageW(hwnd, WM_NULL, 0, 0)
