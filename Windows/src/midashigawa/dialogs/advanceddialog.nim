## Programmatic Win32 "Advanced" dialog, opened modally from the settings
## dialog's Advanced... button. Works on a copy of the Config; OK hands the
## copy back, the settings dialog saves it with its own OK/Apply.
##
## Groups: custom colours, network & fetching, performance & rendering,
## system & integration (autostart, export/import of the config file).

import std/strutils
import winim/lean
import winim/inc/commdlg
import ../config
import ../autostart
import ./wincontrols

const
  DLG_CLASS = "DTAdvanced"
  WND_W     = 486
  WND_H     = 676

  IDC_BGBTN     = 4001
  IDC_TEXTBTN   = 4002
  IDC_ACCBTN    = 4003
  IDC_BGSW      = 4004
  IDC_TEXTSW    = 4005
  IDC_ACCSW     = 4006
  IDC_COLORNOTE = 4007
  IDC_UA        = 4010
  IDC_PROXY     = 4011
  IDC_PARALLEL  = 4012
  IDC_TIMEOUT   = 4013
  IDC_FPS       = 4020
  IDC_HOVER     = 4021
  IDC_FULLSCR   = 4022
  IDC_AUTOSTART = 4030
  IDC_EXPORT    = 4031
  IDC_IMPORT    = 4032
  IDC_OK        = IDOK
  IDC_CANCEL    = IDCANCEL

  CC_RGBINIT    = 0x00000001'i32
  CC_FULLOPEN   = 0x00000002'i32
  CC_ENABLEHOOK = 0x00000010'i32

var
  gDlg: HWND
  gWork: Config
  gAccepted: bool
  gSwatchBrush: array[3, HBRUSH]   # bg, text, accent

proc colorRef(rgb: int): COLORREF =
  ## 0xRRGGBB -> COLORREF (0x00BBGGRR)
  COLORREF(((rgb and 0xFF) shl 16) or (rgb and 0xFF00) or ((rgb shr 16) and 0xFF))

proc fromColorRef(c: COLORREF): int =
  int(((c.int and 0xFF) shl 16) or (c.int and 0xFF00) or ((c.int shr 16) and 0xFF))

proc setSwatch(idx: int, rgb: int) =
  if gSwatchBrush[idx] != 0: discard DeleteObject(cast[HGDIOBJ](gSwatchBrush[idx]))
  gSwatchBrush[idx] = CreateSolidBrush(colorRef(rgb))
  if gDlg != 0: discard InvalidateRect(GetDlgItem(gDlg, int32(IDC_BGSW + idx)), nil, TRUE)

proc setText(hwnd: HWND, id: int, s: string) =
  discard SetWindowTextW(GetDlgItem(hwnd, id.int32), newWideCString(s))

proc setCheck(hwnd: HWND, id: int, on: bool) =
  discard SendDlgItemMessageW(hwnd, id.int32, BM_SETCHECK,
                              if on: BST_CHECKED else: BST_UNCHECKED, 0)

proc group(parent: HWND, title: string, x, y, w, h: int32) =
  discard CreateWindowExW(DWORD(0), "BUTTON", title,
    DWORD(WS_CHILD or WS_VISIBLE or BS_GROUPBOX), x, y, w, h,
    parent, 0, GetModuleHandleW(nil), nil)

proc swatch(parent: HWND, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", "",
    DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or SS_LEFT),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

proc addTabStop(child: HWND, lp: LPARAM): WINBOOL {.stdcall.} =
  var cls: array[8, WCHAR]
  discard GetClassNameW(child, cast[LPWSTR](addr cls[0]), 8)
  let isButton = cls[0] == WCHAR('B')
  let isEdit   = cls[0] == WCHAR('E')
  if isEdit or (isButton and (GetWindowLongW(child, GWL_STYLE) and 0xF) != BS_GROUPBOX):
    discard SetWindowLongW(child, GWL_STYLE, GetWindowLongW(child, GWL_STYLE) or WS_TABSTOP)
  1

proc updateColorState(hwnd: HWND) =
  setText(hwnd, IDC_COLORNOTE,
          if gWork.themeKind == tkCustom: "Used by Theme: Custom."
          else: "Changing a colour switches Theme to Custom.")
  setSwatch(0, gWork.customBg); setSwatch(1, gWork.customText); setSwatch(2, gWork.customAccent)

proc populate(hwnd: HWND) =
  setText(hwnd, IDC_UA,       gWork.userAgent)
  setText(hwnd, IDC_PROXY,    gWork.proxyServer)
  setText(hwnd, IDC_PARALLEL, $gWork.parallelRequests)
  setText(hwnd, IDC_TIMEOUT,  $gWork.feedTimeoutSec)
  setText(hwnd, IDC_FPS,      $gWork.maxFps)
  setCheck(hwnd, IDC_HOVER,   gWork.pauseOnHover)
  setCheck(hwnd, IDC_FULLSCR, gWork.pauseOnFullscreen)
  setCheck(hwnd, IDC_AUTOSTART, isAutostart())   # the registry is the truth
  updateColorState(hwnd)

proc readControls(hwnd: HWND) =
  gWork.userAgent         = getEditTextW(hwnd, IDC_UA).strip()
  gWork.proxyServer       = getEditTextW(hwnd, IDC_PROXY).strip()
  gWork.parallelRequests  = clamp(getSpinInt(hwnd, IDC_PARALLEL), 1, 16)
  gWork.feedTimeoutSec    = max(1, getSpinInt(hwnd, IDC_TIMEOUT))
  let fps = getSpinInt(hwnd, IDC_FPS)
  gWork.maxFps            = if fps <= 0: 0 else: clamp(fps, 10, 240)
  gWork.pauseOnHover      = getCheckBox(hwnd, IDC_HOVER)
  gWork.pauseOnFullscreen = getCheckBox(hwnd, IDC_FULLSCR)
  gWork.autostart         = getCheckBox(hwnd, IDC_AUTOSTART)

var gCustColors: array[16, COLORREF]

proc pickColor(hwnd: HWND, current: int): int =
  ## Native colour dialog; returns `current` when cancelled.
  var cc: TCHOOSECOLORW
  cc.lStructSize  = DWORD(sizeof(TCHOOSECOLORW))
  cc.hwndOwner    = hwnd
  cc.rgbResult    = colorRef(current)
  cc.lpCustColors = addr gCustColors[0]
  cc.Flags        = DWORD(CC_RGBINIT or CC_FULLOPEN or CC_ENABLEHOOK)
  cc.lpfnHook     = darkDialogHook
  if ChooseColorW(addr cc) != 0: fromColorRef(cc.rgbResult) else: current

proc changeColor(hwnd: HWND, current: int, idx: int) =
  ## Picks a new colour for swatch `idx`; an actual change makes the theme Custom.
  let picked = pickColor(hwnd, current)
  if picked == current: return
  case idx
  of 0: gWork.customBg = picked
  of 1: gWork.customText = picked
  else: gWork.customAccent = picked
  gWork.themeKind = tkCustom
  setSwatch(idx, picked)
  updateColorState(hwnd)

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.json; "" when cancelled.
  var buf: array[520, WCHAR]
  if save:
    let name = newWideCString("midashigawa-config.json")
    copyMem(addr buf[0], unsafeAddr name[0], (name.len + 1) * 2)
  var ofn: OPENFILENAMEW
  ofn.lStructSize = DWORD(sizeof(OPENFILENAMEW))
  ofn.hwndOwner   = hwnd
  # newWideCString stops at the first NUL, so build the double-NUL filter by hand
  var filterBuf: seq[WCHAR]
  for part in ["JSON files (*.json)", "*.json", "All files (*.*)", "*.*"]:
    let w = newWideCString(part)
    for i in 0 ..< w.len: filterBuf.add(WCHAR(w[i]))
    filterBuf.add(WCHAR(0))
  filterBuf.add(WCHAR(0))
  ofn.lpstrFilter = cast[LPCWSTR](addr filterBuf[0])
  ofn.lpstrFile   = cast[LPWSTR](addr buf[0])
  ofn.nMaxFile    = 520
  ofn.lpstrDefExt = "json"
  ofn.Flags       = DWORD(if save: OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST
                          else: OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST)
  let ok = if save: GetSaveFileNameW(addr ofn) else: GetOpenFileNameW(addr ofn)
  if ok != 0: result = $cast[WideCString](addr buf[0])

proc doExport(hwnd: HWND) =
  readControls(hwnd)
  let path = fileDialog(hwnd, true)
  if path.len == 0: return
  try:
    saveConfig(gWork, path)
  except CatchableError as e:
    discard MessageBoxW(hwnd, newWideCString("Could not write the file:\n" & e.msg),
                        "Export Config", MB_OK or MB_ICONERROR)

proc doImport(hwnd: HWND) =
  let path = fileDialog(hwnd, false)
  if path.len == 0: return
  if not isConfigFile(path):
    discard MessageBoxW(hwnd, "This is not a Midashigawa config file.",
                        "Import Config", MB_OK or MB_ICONWARNING)
    return
  var imported = loadConfig(path)
  # the window's place and size belong to this machine, not to the file
  imported.windowX = gWork.windowX; imported.windowY = gWork.windowY
  imported.screenName = gWork.screenName; imported.tickerWidth = gWork.tickerWidth
  imported.debugWidth = gWork.debugWidth; imported.debugHeight = gWork.debugHeight
  gWork = imported
  populate(hwnd)
  discard MessageBoxW(hwnd, "Imported. Press OK in Settings to apply it (Cancel discards it).",
                      "Import Config", MB_OK or MB_ICONINFORMATION)

proc advancedWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                     lParam: LPARAM): LRESULT {.stdcall.} =
  # colour swatches are painted with their colour (before the theme handler)
  if msg == WM_CTLCOLORSTATIC:
    for i in 0 .. 2:
      if HWND(lParam) == GetDlgItem(hwnd, (IDC_BGSW + i).int32) and gSwatchBrush[i] != 0:
        return cast[LRESULT](gSwatchBrush[i])
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    let GX = 8'i32; let GW = 456'i32           # group box x / width
    let L = 24'i32; let EX = 180'i32; let R = 448'i32
    var y: int32 = 8

    # -- Custom colours
    group(hwnd, "Custom Colors", GX, y, GW, 140)
    var gy = y + 22
    makeButton(hwnd, "Background Color...", L, gy, 190, 26, IDC_BGBTN)
    swatch(hwnd, L + 202, gy + 2, 60, 22, IDC_BGSW); gy += 32
    makeButton(hwnd, "Text Color...", L, gy, 190, 26, IDC_TEXTBTN)
    swatch(hwnd, L + 202, gy + 2, 60, 22, IDC_TEXTSW); gy += 32
    makeButton(hwnd, "Accent / Hover Color...", L, gy, 190, 26, IDC_ACCBTN)
    swatch(hwnd, L + 202, gy + 2, 60, 22, IDC_ACCSW); gy += 32
    discard CreateWindowExW(DWORD(0), "STATIC", "", DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
      L, gy, R - L, 16, hwnd, HMENU(IDC_COLORNOTE), GetModuleHandleW(nil), nil)
    y += 152

    # -- Network & fetching
    group(hwnd, "Network && Fetching", GX, y, GW, 158)
    gy = y + 22
    makeLabel(hwnd, "User agent:", L, gy + 3, 150, 20)
    discard makeEdit(hwnd, "", EX, gy, R - EX, 22, IDC_UA); gy += 32
    makeLabel(hwnd, "HTTP proxy (host:port):", L, gy + 3, 154, 20)
    discard makeEdit(hwnd, "", EX, gy, R - EX, 22, IDC_PROXY); gy += 32
    makeLabel(hwnd, "Parallel requests:", L, gy + 3, 150, 20)
    discard makeEdit(hwnd, "", EX, gy, 80, 22, IDC_PARALLEL)
    makeLabel(hwnd, "(1-16, one host at a time)", EX + 90, gy + 3, 170, 20); gy += 32
    makeLabel(hwnd, "Feed timeout (sec):", L, gy + 3, 150, 20)
    discard makeEdit(hwnd, "", EX, gy, 80, 22, IDC_TIMEOUT)
    y += 170

    # -- Performance & rendering
    group(hwnd, "Performance && Rendering", GX, y, GW, 118)
    gy = y + 22
    makeLabel(hwnd, "Max frame rate (FPS):", L, gy + 3, 154, 20)
    discard makeEdit(hwnd, "", EX, gy, 80, 22, IDC_FPS)
    makeLabel(hwnd, "(0 = display rate)", EX + 90, gy + 3, 170, 20); gy += 32
    discard makeCheck(hwnd, "Pause ticker on mouse hover", L, gy, R - L, 22, IDC_HOVER, false); gy += 26
    discard makeCheck(hwnd, "Pause when fullscreen application is running", L, gy, R - L, 22, IDC_FULLSCR, false)
    y += 130

    # -- System & integration
    group(hwnd, "System && Integration", GX, y, GW, 94)
    gy = y + 22
    discard makeCheck(hwnd, "Start automatically with Windows", L, gy, R - L, 22, IDC_AUTOSTART, false); gy += 30
    makeButton(hwnd, "Export Config...", L, gy, 130, 26, IDC_EXPORT)
    makeButton(hwnd, "Import Config...", L + 142, gy, 130, 26, IDC_IMPORT)
    y += 106

    makeButton(hwnd, "OK",     R - 168 + 8, y + 8, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", R -  80 + 8, y + 8, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStop, 0)
    populate(hwnd)
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    case id
    of IDC_BGBTN:   changeColor(hwnd, gWork.customBg, 0)
    of IDC_TEXTBTN: changeColor(hwnd, gWork.customText, 1)
    of IDC_ACCBTN:  changeColor(hwnd, gWork.customAccent, 2)
    of IDC_EXPORT:  doExport(hwnd)
    of IDC_IMPORT:  doImport(hwnd)
    of IDC_OK:
      readControls(hwnd)
      gAccepted = true
      DestroyWindow(hwnd)
    of IDC_CANCEL:
      DestroyWindow(hwnd)
    else: discard
    result = 0

  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0

  of WM_DESTROY:
    gDlg = 0
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

var classRegistered = false

proc showAdvancedSettingsDialog*(hwndParent: HWND, cfg: var Config): bool =
  ## Modal: blocks (running its own message loop) until closed. Returns true
  ## and updates `cfg` only when OK was pressed.
  if gDlg != 0: return false
  if not classRegistered:
    var wc: WNDCLASSEXW
    wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
    wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
    wc.lpfnWndProc   = advancedWndProc
    wc.hInstance     = GetModuleHandleW(nil)
    wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
    let wsClass      = +$DLG_CLASS
    wc.lpszClassName = wsClass
    wc.hCursor       = LoadCursorW(0, IDC_ARROW)
    discard RegisterClassExW(addr wc)
    classRegistered = true
  gWork     = cfg
  gAccepted = false
  discard EnableWindow(hwndParent, FALSE)
  # owned by the settings dialog, so it stays above it even though that is topmost
  gDlg = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    "Advanced Settings",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    hwndParent, 0, GetModuleHandleW(nil), nil)
  var msg: MSG
  while gDlg != 0:
    let r = GetMessageW(addr msg, 0, 0, 0)
    if r == 0:                       # WM_QUIT: pass it on to the main loop
      PostQuitMessage(int32(msg.wParam))
      break
    if r < 0: break
    if IsDialogMessageW(gDlg, addr msg) == 0:
      TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
  discard EnableWindow(hwndParent, TRUE)
  discard SetForegroundWindow(hwndParent)
  for b in gSwatchBrush.mitems:
    if b != 0: discard DeleteObject(cast[HGDIOBJ](b)); b = 0
  if gAccepted: cfg = gWork
  result = gAccepted
