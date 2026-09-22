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
import ../theme
import ../autostart
import ./wincontrols

const
  DLG_CLASS* = "DTAdvanced"
  WND_W     = 486
  WND_H     = 774

  IDC_BGBTN*        = 4001
  IDC_TEXTBTN*      = 4002
  IDC_ACCBTN*       = 4003
  IDC_HIGHLIGHTBTN* = 4004
  IDC_BGSW*         = 4005
  IDC_TEXTSW*       = 4006
  IDC_ACCSW*        = 4007
  IDC_HIGHLIGHTSW*  = 4008
  IDC_COLORNOTE*    = 4009
  IDC_UA*        = 4010
  IDC_PROXY*     = 4011
  IDC_PARALLEL*  = 4012
  IDC_TIMEOUT*   = 4013
  IDC_WHOLEWORD* = 4014
  IDC_FPS*       = 4020
  IDC_HOVER*     = 4021
  IDC_FULLSCR*   = 4022
  IDC_AUTOSTART* = 4030
  IDC_EXPORT*    = 4031
  IDC_IMPORT*    = 4032
  IDC_OK*        = IDOK
  IDC_CANCEL*    = IDCANCEL

  CC_RGBINIT    = 0x00000001'i32
  CC_FULLOPEN   = 0x00000002'i32
  CC_ENABLEHOOK = 0x00000010'i32

const swatchIds = [IDC_BGSW, IDC_TEXTSW, IDC_ACCSW, IDC_HIGHLIGHTSW]

var
  gDlg: HWND
  gWork: Config
  gAccepted: bool
  gSwatchBrush: array[4, HBRUSH]   # bg, text, accent, highlight

proc colorRef(rgb: int): COLORREF = COLORREF(swapRb(rgb))   # 0xRRGGBB -> COLORREF (0x00BBGGRR)
proc fromColorRef(value: COLORREF): int = swapRb(value.int)

proc setSwatch(idx: int, rgb: int) =
  if gSwatchBrush[idx] != 0: discard DeleteObject(cast[HGDIOBJ](gSwatchBrush[idx]))
  gSwatchBrush[idx] = CreateSolidBrush(colorRef(rgb))
  if gDlg != 0: discard InvalidateRect(GetDlgItem(gDlg, int32(swatchIds[idx])), nil, TRUE)

proc setText(hwnd: HWND, id: int, text: string) =
  discard SetWindowTextW(GetDlgItem(hwnd, id.int32), newWideCString(text))

proc group(parent: HWND, title: string, x, y, w, h: int32) =
  discard CreateWindowExW(DWORD(0), "BUTTON", title,
    DWORD(WS_CHILD or WS_VISIBLE or BS_GROUPBOX), x, y, w, h,
    parent, 0, GetModuleHandleW(nil), nil)

proc swatch(parent: HWND, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", "",
    DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or SS_LEFT),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

proc updateColorState(hwnd: HWND) =
  setText(hwnd, IDC_COLORNOTE,
          if gWork.themeKind == tkCustom: "Used by Theme: Custom."
          else: "Changing background/text/accent switches Theme to Custom.")
  setSwatch(0, gWork.customBg); setSwatch(1, gWork.customText); setSwatch(2, gWork.customAccent)
  setSwatch(3, gWork.customHighlight)

proc populate(hwnd: HWND) =
  setText(hwnd, IDC_UA,       gWork.userAgent)
  setText(hwnd, IDC_PROXY,    gWork.proxyServer)
  setText(hwnd, IDC_PARALLEL, $gWork.parallelRequests)
  setText(hwnd, IDC_TIMEOUT,  $gWork.feedTimeoutSec)
  setText(hwnd, IDC_FPS,      $gWork.maxFps)
  setCheckBox(hwnd, IDC_HOVER,   gWork.pauseOnHover)
  setCheckBox(hwnd, IDC_FULLSCR, gWork.pauseOnFullscreen)
  setCheckBox(hwnd, IDC_AUTOSTART, isAutostart())   # the registry is the truth
  setCheckBox(hwnd, IDC_WHOLEWORD, gWork.wholeWordKeywords)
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
  gWork.wholeWordKeywords = getCheckBox(hwnd, IDC_WHOLEWORD)

var gCustColors: array[16, COLORREF]

proc pickColor(hwnd: HWND, current: int): int =
  ## Native colour dialog; returns `current` when cancelled.
  var chooseColor: TCHOOSECOLORW
  chooseColor.lStructSize  = DWORD(sizeof(TCHOOSECOLORW))
  chooseColor.hwndOwner    = hwnd
  chooseColor.rgbResult    = colorRef(current)
  chooseColor.lpCustColors = addr gCustColors[0]
  chooseColor.Flags        = DWORD(CC_RGBINIT or CC_FULLOPEN or CC_ENABLEHOOK)
  chooseColor.lpfnHook     = darkDialogHook
  if ChooseColorW(addr chooseColor) != 0: fromColorRef(chooseColor.rgbResult) else: current

proc changeColor(hwnd: HWND, current: int, idx: int) =
  ## Picks a new colour for swatch `idx` (0=bg, 1=text, 2=accent); an actual
  ## change makes the theme Custom.
  let picked = pickColor(hwnd, current)
  if picked == current: return
  case idx
  of 0: gWork.customBg = picked
  of 1: gWork.customText = picked
  else: gWork.customAccent = picked
  gWork.themeKind = tkCustom
  setSwatch(idx, picked)
  updateColorState(hwnd)

proc changeHighlightColor(hwnd: HWND) =
  ## The highlight colour applies in every theme, not just Custom, so picking
  ## one doesn't switch the theme the way background/text/accent do.
  let picked = pickColor(hwnd, gWork.customHighlight)
  if picked == gWork.customHighlight: return
  gWork.customHighlight = picked
  setSwatch(3, picked)

var pickFile*: proc(save: bool): string {.nimcall.}   # test seam: replaces the common file dialog

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.json; "" when cancelled.
  if not pickFile.isNil: return pickFile(save)
  var pathBuf: array[520, WCHAR]
  if save:
    let name = newWideCString("midashigawa-config.json")
    copyMem(addr pathBuf[0], unsafeAddr name[0], (name.len + 1) * 2)
  var openFileName: OPENFILENAMEW
  openFileName.lStructSize = DWORD(sizeof(OPENFILENAMEW))
  openFileName.hwndOwner   = hwnd
  # newWideCString stops at the first NUL, so build the double-NUL filter by hand
  var filterBuf: seq[WCHAR]
  for part in ["JSON files (*.json)", "*.json", "All files (*.*)", "*.*"]:
    let wideFilter = newWideCString(part)
    for idx in 0 ..< wideFilter.len: filterBuf.add(WCHAR(wideFilter[idx]))
    filterBuf.add(WCHAR(0))
  filterBuf.add(WCHAR(0))
  openFileName.lpstrFilter = cast[LPCWSTR](addr filterBuf[0])
  openFileName.lpstrFile   = cast[LPWSTR](addr pathBuf[0])
  openFileName.nMaxFile    = 520
  openFileName.lpstrDefExt = "json"
  openFileName.Flags       = DWORD(if save: OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST
                          else: OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST)
  let dialogResult = if save: GetSaveFileNameW(addr openFileName) else: GetOpenFileNameW(addr openFileName)
  if dialogResult != 0: result = $cast[WideCString](addr pathBuf[0])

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
    for idx, id in swatchIds:
      if HWND(lParam) == GetDlgItem(hwnd, id.int32) and gSwatchBrush[idx] != 0:
        return cast[LRESULT](gSwatchBrush[idx])
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    let groupX = 8'i32; let groupWidth = 456'i32           # group box x / width
    let labelX = 24'i32; let editX = 180'i32; let rightEdge = 448'i32
    var rowY: int32 = 8

    # -- Custom colours
    group(hwnd, "Custom Colors", groupX, rowY, groupWidth, 172)
    var innerY = rowY + 22
    makeButton(hwnd, "Background Color...", labelX, innerY, 190, 26, IDC_BGBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_BGSW); innerY += 32
    makeButton(hwnd, "Text Color...", labelX, innerY, 190, 26, IDC_TEXTBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_TEXTSW); innerY += 32
    makeButton(hwnd, "Accent / Hover Color...", labelX, innerY, 190, 26, IDC_ACCBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_ACCSW); innerY += 32
    makeButton(hwnd, "Highlight Color...", labelX, innerY, 190, 26, IDC_HIGHLIGHTBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_HIGHLIGHTSW); innerY += 32
    discard CreateWindowExW(DWORD(0), "STATIC", "", DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
      labelX, innerY, rightEdge - labelX, 16, hwnd, HMENU(IDC_COLORNOTE), GetModuleHandleW(nil), nil)
    rowY += 184

    # -- Keyword matching
    group(hwnd, "Keyword Matching", groupX, rowY, groupWidth, 56)
    innerY = rowY + 22
    discard makeSwitch(hwnd, "Match whole words only", labelX, editX, innerY, IDC_WHOLEWORD, false)
    rowY += 66

    # -- Network & fetching
    group(hwnd, "Network && Fetching", groupX, rowY, groupWidth, 158)
    innerY = rowY + 22
    makeLabel(hwnd, "User agent:", labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, rightEdge - editX, 22, IDC_UA); innerY += 32
    makeLabel(hwnd, "HTTP proxy (host:port):", labelX, innerY + 3, 154, 20)
    discard makeEdit(hwnd, "", editX, innerY, rightEdge - editX, 22, IDC_PROXY); innerY += 32
    makeLabel(hwnd, "Parallel requests:", labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_PARALLEL)
    makeLabel(hwnd, "(1-16, one host at a time)", editX + 90, innerY + 3, 170, 20); innerY += 32
    makeLabel(hwnd, "Feed timeout (sec):", labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_TIMEOUT)
    rowY += 170

    # -- Performance & rendering
    group(hwnd, "Performance && Rendering", groupX, rowY, groupWidth, 118)
    innerY = rowY + 22
    makeLabel(hwnd, "Max frame rate (FPS):", labelX, innerY + 3, 154, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_FPS)
    makeLabel(hwnd, "(0 = display rate)", editX + 90, innerY + 3, 170, 20); innerY += 32
    discard makeSwitch(hwnd, "Pause on hover", labelX, editX, innerY, IDC_HOVER, false); innerY += 26
    discard makeSwitch(hwnd, "Pause in fullscreen", labelX, editX, innerY, IDC_FULLSCR, false)
    rowY += 130

    # -- System & integration
    group(hwnd, "System && Integration", groupX, rowY, groupWidth, 94)
    innerY = rowY + 22
    discard makeSwitch(hwnd, "Start with Windows", labelX, editX, innerY, IDC_AUTOSTART, false); innerY += 30
    makeButton(hwnd, "Export Config...", labelX, innerY, 130, 26, IDC_EXPORT)
    makeButton(hwnd, "Import Config...", labelX + 142, innerY, 130, 26, IDC_IMPORT)
    rowY += 106

    makeButton(hwnd, "OK",     rightEdge - 168 + 8, rowY + 8, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", rightEdge -  80 + 8, rowY + 8, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    populate(hwnd)
    result = 0

  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    case ctrlId
    of IDC_BGBTN:        changeColor(hwnd, gWork.customBg, 0)
    of IDC_TEXTBTN:      changeColor(hwnd, gWork.customText, 1)
    of IDC_ACCBTN:       changeColor(hwnd, gWork.customAccent, 2)
    of IDC_HIGHLIGHTBTN: changeHighlightColor(hwnd)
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

proc showAdvancedSettingsDialog*(hwndParent: HWND, cfg: var Config): bool =
  ## Modal: blocks (running its own message loop) until closed. Returns true
  ## and updates `cfg` only when OK was pressed.
  if gDlg != 0: return false
  registerDialogClass(DLG_CLASS, advancedWndProc)
  gWork     = cfg
  gAccepted = false
  # owned by the settings dialog, so it stays above it even though that is topmost
  gDlg = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    "Advanced Settings",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    hwndParent, 0, GetModuleHandleW(nil), nil)
  runModal(hwndParent, gDlg)
  for brush in gSwatchBrush.mitems:
    if brush != 0: discard DeleteObject(cast[HGDIOBJ](brush)); brush = 0
  if gAccepted: cfg = gWork
  result = gAccepted
