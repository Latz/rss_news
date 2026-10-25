## Popup menu shown from the ticker's hamburger overlay.

import winim/lean
import ./wincontrols

const
  # menu command IDs, delivered to the ticker window as WM_COMMAND
  IDM_REFRESH*  = 1001   # "Refresh Now"
  IDM_ONTOP*    = 1002   # "Always on Top" (checkable)
  IDM_SETTINGS* = 1004   # "Settings..."
  IDM_DEBUG*    = 1005   # "Debug..."
  IDM_QUIT*     = 1006   # "Quit"
  IDM_SAVED*    = 1007   # "Saved Articles (N)..."

  # ids of the headline menu; its choice is returned (TPM_RETURNCMD), not posted
  IDM_SAVE_LATER = 1
  IDM_OPEN_LINK  = 2

  TPM_TOPMOST   = 0x0800'i32 # not exported by winim's TrackPopupMenu flags

type HeadlineAction* = enum haNone, haSaveLater, haOpenInBrowser

var gPopupMenu: HMENU   # the current menu; rebuilt (and the old one freed) on every open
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

proc buildPopupMenu*(alwaysOnTop: bool, savedCount = 0): HMENU =
  ## Creates the menu, replacing the previous one; the checkmark on "Always on
  ## Top" reflects `alwaysOnTop`.
  if gPopupMenu != 0:
    discard DestroyMenu(gPopupMenu)
  gPopupMenu = CreatePopupMenu()
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_REFRESH),  "Refresh Now")
  let topFlag = UINT(if alwaysOnTop: MF_STRING or MF_CHECKED else: MF_STRING)
  discard AppendMenuW(gPopupMenu, topFlag,       UINT_PTR(IDM_ONTOP),    "Always on Top")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_SAVED),
                      newWideCString("Saved Articles (" & $savedCount & ")..."))
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_SETTINGS), "Settings...")
  discard AppendMenuW(gPopupMenu, MF_SEPARATOR, 0, "")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_DEBUG),    "Debug...")
  discard AppendMenuW(gPopupMenu, MF_STRING,    UINT_PTR(IDM_QUIT),     "Quit")
  gPopupMenu

proc showPopupMenu*(hwnd: HWND, x, y: int32, alwaysOnTop: bool, savedCount = 0) =
  ## Opens the menu at screen position (x, y), bottom-aligned, and blocks until
  ## it is dismissed; the chosen command arrives at `hwnd` as WM_COMMAND.
  allowDarkMenus()
  let menu = buildPopupMenu(alwaysOnTop, savedCount)
  discard SetForegroundWindow(hwnd)   # else the menu would not close when clicking elsewhere
  # TPM_TOPMOST: the ticker window is WS_EX_TOPMOST by default (Always on
  # Top), and a plain TrackPopupMenu popup isn't placed in that z-band on
  # its own -- without this flag the menu opens invisibly behind it.
  discard TrackPopupMenu(menu, TPM_RIGHTBUTTON or TPM_BOTTOMALIGN or TPM_TOPMOST,
                          x, y, 0, hwnd, nil)
  discard PostMessageW(hwnd, WM_NULL, 0, 0)   # documented TrackPopupMenu workaround so the menu closes reliably

proc chooseHeadlineAction*(hwnd: HWND, x, y: int32): HeadlineAction =
  ## Right-click menu of a headline at screen position (x, y). Blocks until it
  ## is dismissed and returns the choice (haNone if dismissed).
  allowDarkMenus()
  let menu = CreatePopupMenu()
  if menu == 0: return haNone
  defer: discard DestroyMenu(menu)
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDM_SAVE_LATER), newWideCString("📥 Save to Read Later"))
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDM_OPEN_LINK),  newWideCString("🌐 Open in Browser"))
  discard SetForegroundWindow(hwnd)   # else the menu would not close when clicking elsewhere
  let choice = TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON or TPM_TOPMOST, x, y, 0, hwnd, nil)
  discard PostMessageW(hwnd, WM_NULL, 0, 0)   # same TrackPopupMenu workaround as showPopupMenu
  case choice
  of IDM_SAVE_LATER: haSaveLater
  of IDM_OPEN_LINK:  haOpenInBrowser
  else:              haNone
