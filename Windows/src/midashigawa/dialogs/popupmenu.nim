## Popup menu shown from the ticker's hamburger overlay.

import winim/lean
import ../tickerwindow
import ./wincontrols

const
  IDM_REFRESH*  = 1001
  IDM_ONTOP*    = 1002
  IDM_SETTINGS* = 1004
  IDM_DEBUG*    = 1005
  IDM_QUIT*     = 1006

  TPM_TOPMOST   = 0x0800'i32 # not exported by winim's TrackPopupMenu flags

var gPopupMenu: HMENU
proc allowDarkMenus() =
  ## Native popup menus have no documented dark mode. uxtheme's unnamed exports
  ## SetPreferredAppMode (#135) and FlushMenuThemes (#136), which Explorer and
  ## Notepad use, make them follow the system app mode (Win10 1903+/Win11).
  ## uxtheme caches that mode per process, so every call first re-reads it
  ## (RefreshImmersiveColorPolicyState, #104) -- otherwise the menu keeps the
  ## theme it had at first use after the user switches Windows between light
  ## and dark. Missing on older Windows -> silently stays light.
  let lib = LoadLibraryW("uxtheme.dll")
  if lib == 0: return
  let refresh = GetProcAddress(lib, cast[LPCSTR](104))
  let setMode = GetProcAddress(lib, cast[LPCSTR](135))
  let flush   = GetProcAddress(lib, cast[LPCSTR](136))
  if refresh != nil:
    cast[proc() {.stdcall.}](refresh)()
  if setMode != nil:
    # PreferredAppMode: 1 = AllowDark (follow Windows), 2 = ForceDark, 3 = ForceLight
    let mode = case dialogThemeForce()
               of 1: 2'i32
               of 0: 3'i32
               else: 1'i32
    discard cast[proc(mode: int32): int32 {.stdcall.}](setMode)(mode)
  if flush != nil:
    cast[proc() {.stdcall.}](flush)()

proc buildPopupMenu*(alwaysOnTop: bool): HMENU =
  if gPopupMenu != 0:
    discard DestroyMenu(gPopupMenu)
  gPopupMenu = CreatePopupMenu()
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_REFRESH),  "Refresh Now")
  let topFlag = UINT(if alwaysOnTop: MF_STRING or MF_CHECKED else: MF_STRING)
  discard AppendMenuW(gPopupMenu, topFlag,       UINT_PTR(IDM_ONTOP),    "Always on Top")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_SETTINGS), "Settings...")
  discard AppendMenuW(gPopupMenu, MF_SEPARATOR, 0, "")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_DEBUG),    "Debug...")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_QUIT),     "Quit")
  gPopupMenu

proc showPopupMenu*(hwnd: HWND, x, y: int32, alwaysOnTop: bool) =
  allowDarkMenus()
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
