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
import ../i18n
import ./wincontrols
import ./feedlogdialog

const
  DLG_CLASS* = "DTAdvanced"
  WND_W     = 486
  WND_H     = 806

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
  IDC_LANGUAGE*  = 4033
  IDC_DEBUGLOG*  = 4034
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

proc languageItems(): seq[string] =
  ## "Automatic", then English and the loaded translations (see i18n.languageChoices).
  result.add(tr("Automatic"))
  for choice in languageChoices(): result.add(choice.name)

proc languageCode(index: int): string =
  if index <= 0: AutoSetting
  else:
    let choices = languageChoices()
    if index - 1 < choices.len: choices[index - 1].code else: AutoSetting

proc languageIndex(setting: string): int =
  if setting == AutoSetting: return 0
  for index, choice in languageChoices():
    if cmpIgnoreCase(choice.code, setting) == 0: return index + 1
  0

proc swatch(parent: HWND, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", "",
    DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or SS_LEFT),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

proc updateColorState(hwnd: HWND) =
  setText(hwnd, IDC_COLORNOTE,
          if gWork.themeKind == tkCustom: tr("Used by Theme: Custom.")
          else: tr("Changing background/text/accent switches Theme to Custom."))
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
  discard SendMessageW(GetDlgItem(hwnd, IDC_LANGUAGE), CB_SETCURSEL, WPARAM(languageIndex(gWork.language)), 0)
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
  gWork.language          = languageCode(SendMessageW(GetDlgItem(hwnd, IDC_LANGUAGE), CB_GETCURSEL, 0, 0).int)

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
  pickFileDialog(hwnd, save, tr("JSON files (*.json)"), "*.json", "midashigawa-config.json", "json")

proc doExport(hwnd: HWND) =
  readControls(hwnd)
  let path = fileDialog(hwnd, true)
  if path.len == 0: return
  try:
    saveConfig(gWork, path)
  except CatchableError as e:
    discard MessageBoxW(hwnd, newWideCString(trf("Could not write the file:\n{0}", e.msg)),
                        tr("Export Config"), MB_OK or MB_ICONERROR)

proc doImport(hwnd: HWND) =
  let path = fileDialog(hwnd, false)
  if path.len == 0: return
  if not isConfigFile(path):
    discard MessageBoxW(hwnd, tr("This is not a Midashigawa config file."),
                        tr("Import Config"), MB_OK or MB_ICONWARNING)
    return
  var imported = loadConfig(path)
  # the window's place and size belong to this machine, not to the file
  imported.windowX = gWork.windowX; imported.windowY = gWork.windowY
  imported.screenName = gWork.screenName; imported.tickerWidth = gWork.tickerWidth
  imported.debugWidth = gWork.debugWidth; imported.debugHeight = gWork.debugHeight
  imported.logX = gWork.logX; imported.logY = gWork.logY
  imported.logWidth = gWork.logWidth; imported.logHeight = gWork.logHeight
  gWork = imported
  populate(hwnd)
  discard MessageBoxW(hwnd, tr("Imported. Press OK in Settings to apply it (Cancel discards it)."),
                      tr("Import Config"), MB_OK or MB_ICONINFORMATION)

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
    const groupX = 8'i32; const groupWidth = 456'i32           # group box x / width
    const labelX = 24'i32; const editX = 180'i32; const rightEdge = 448'i32
    var rowY: int32 = 8

    # -- Custom colours
    group(hwnd, tr("Custom Colors"), groupX, rowY, groupWidth, 172)
    var innerY = rowY + 22
    makeButton(hwnd, tr("Background Color..."), labelX, innerY, 190, 26, IDC_BGBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_BGSW); innerY += 32
    makeButton(hwnd, tr("Text Color..."), labelX, innerY, 190, 26, IDC_TEXTBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_TEXTSW); innerY += 32
    makeButton(hwnd, tr("Accent / Hover Color..."), labelX, innerY, 190, 26, IDC_ACCBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_ACCSW); innerY += 32
    makeButton(hwnd, tr("Highlight Color..."), labelX, innerY, 190, 26, IDC_HIGHLIGHTBTN)
    swatch(hwnd, labelX + 202, innerY + 2, 60, 22, IDC_HIGHLIGHTSW); innerY += 32
    discard CreateWindowExW(DWORD(0), "STATIC", "", DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
      labelX, innerY, rightEdge - labelX, 16, hwnd, HMENU(IDC_COLORNOTE), GetModuleHandleW(nil), nil)
    rowY += 184

    # -- Keyword matching
    group(hwnd, tr("Keyword Matching"), groupX, rowY, groupWidth, 56)
    innerY = rowY + 22
    discard makeSwitch(hwnd, tr("Match whole words only"), labelX, editX, innerY, IDC_WHOLEWORD, false)
    rowY += 66

    # -- Network & fetching
    group(hwnd, tr("Network && Fetching"), groupX, rowY, groupWidth, 158)
    innerY = rowY + 22
    makeLabel(hwnd, tr("User agent:"), labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, rightEdge - editX, 22, IDC_UA); innerY += 32
    makeLabel(hwnd, tr("HTTP proxy (host:port):"), labelX, innerY + 3, 154, 20)
    discard makeEdit(hwnd, "", editX, innerY, rightEdge - editX, 22, IDC_PROXY); innerY += 32
    makeLabel(hwnd, tr("Parallel requests:"), labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_PARALLEL)
    makeLabel(hwnd, tr("(1-16, one host at a time)"), editX + 90, innerY + 3, 170, 20); innerY += 32
    makeLabel(hwnd, tr("Feed timeout (sec):"), labelX, innerY + 3, 150, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_TIMEOUT)
    rowY += 170

    # -- Performance & rendering
    group(hwnd, tr("Performance && Rendering"), groupX, rowY, groupWidth, 118)
    innerY = rowY + 22
    makeLabel(hwnd, tr("Max frame rate (FPS):"), labelX, innerY + 3, 154, 20)
    discard makeEdit(hwnd, "", editX, innerY, 80, 22, IDC_FPS)
    makeLabel(hwnd, tr("(0 = display rate)"), editX + 90, innerY + 3, 170, 20); innerY += 32
    discard makeSwitch(hwnd, tr("Pause on hover"), labelX, editX, innerY, IDC_HOVER, false); innerY += 26
    discard makeSwitch(hwnd, tr("Pause in fullscreen"), labelX, editX, innerY, IDC_FULLSCR, false)
    rowY += 130

    # -- System & integration
    group(hwnd, tr("System && Integration"), groupX, rowY, groupWidth, 126)
    innerY = rowY + 22
    discard makeSwitch(hwnd, tr("Start with Windows"), labelX, editX, innerY, IDC_AUTOSTART, false); innerY += 30
    makeButton(hwnd, tr("Export Config..."), labelX, innerY, 130, 26, IDC_EXPORT)
    makeButton(hwnd, tr("Import Config..."), labelX + 142, innerY, 130, 26, IDC_IMPORT)
    makeButton(hwnd, tr("Debug..."), labelX + 284, innerY, 130, 26, IDC_DEBUGLOG)
    innerY += 32
    makeLabel(hwnd, tr("Language:"), labelX, innerY + 3, 150, 20)
    let languageCombo = CreateWindowExW(DWORD(0), "COMBOBOX", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or CBS_DROPDOWNLIST),
      editX, innerY, 200, 160, hwnd, HMENU(IDC_LANGUAGE), GetModuleHandleW(nil), nil)
    for item in languageItems():
      let wideItem = newWideCString(item)
      discard SendMessageW(languageCombo, CB_ADDSTRING, 0, cast[LPARAM](unsafeAddr wideItem[0]))
    rowY += 138

    makeButton(hwnd, tr("OK"),     rightEdge - 168 + 8, rowY + 8, 80, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"), rightEdge -  80 + 8, rowY + 8, 80, 28, IDC_CANCEL)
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
    of IDC_DEBUGLOG:
      if not feedLogOpener.isNil: feedLogOpener(GetWindow(hwnd, GW_OWNER))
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
  # owned by the settings dialog, so it always stays above it
  gDlg = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    tr("Advanced Settings"),
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    hwndParent, 0, GetModuleHandleW(nil), nil)
  runModal(hwndParent, gDlg)
  for brush in gSwatchBrush.mitems:
    if brush != 0: discard DeleteObject(cast[HGDIOBJ](brush)); brush = 0
  if gAccepted: cfg = gWork
  result = gAccepted
