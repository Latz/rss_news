## Programmatic Win32 settings dialog. Mirrors the Wayland version's field
## set. Calls onSave with the updated Config on OK; calls it with the
## original config on Cancel so the caller can revert any live preview.

import winim/lean
import winim/inc/commdlg
import ../config
import ../i18n
import ../theme
import ./wincontrols
import ./advanceddialog
import ./feedmanager

proc InitCommonControls() {.stdcall, dynlib: "comctl32.dll", importc.}



const
  DLG_CLASS*  = "DTSettings"
  WND_W      = 440
  WND_H      = 528

  # Control IDs
  IDC_FEEDMGR*    = 2023
  IDC_REFRESH*    = 2002
  IDC_SPEED*      = 2003
  IDC_MAXITEMS*   = 2004
  IDC_MINITEMS*   = 2001
  IDC_FONTBTN*    = 2006   # "Change..." button next to the read-only font edit
  IDC_FONTEDIT*   = 2020
  IDC_ADVANCED*   = 2019
  IDC_OLDDAYS*    = 2009
  IDC_OLDHOURS*   = 2010
  IDC_REMOVEOLD*  = 2011
  IDC_ONTOP*      = 2013
  IDC_OPACITY*    = 2014
  IDC_OPACITYLBL* = 2015
  IDC_APPLY*      = 2016
  IDC_TIMESTAMP*  = 2017
  IDC_THEME*      = 2021
  IDC_OK*         = IDOK
  IDC_CANCEL*     = IDCANCEL

  # Trackbar messages (commctrl)
  TBM_GETPOS   = 0x0400
  TBM_SETRANGE = 0x0406
  TBM_SETPOS   = 0x0405
  TBS_AUTOTICKS = 0x0001'i32

  # ChooseFont flags
  CF_SCREENFONTS         = 0x00000001'i32
  CF_INITTOLOGFONTSTRUCT = 0x00000040'i32
  CF_NOVERTFONTS         = 0x01000000'i32

type SettingsCtx = object
  original:  Config
  current:   Config
  onSave:    proc(cfg: Config) {.closure.}
  onPreview: proc(cfg: Config) {.closure.}

var gCtx: SettingsCtx
var gDlgHwnd: HWND

proc readDialogToConfig(hwnd: HWND): Config =
  result = gCtx.current
  # result.feeds is edited in the feed manager and travels along in gCtx.current
  result.refreshIntervalMinutes = max(1, getSpinInt(hwnd, IDC_REFRESH))
  result.scrollSpeedPxPerSec    = max(1, getSpinInt(hwnd, IDC_SPEED))
  result.maxItemsPerFeed        = max(1, getSpinInt(hwnd, IDC_MAXITEMS))
  result.minItemsPerFeed        = max(0, getSpinInt(hwnd, IDC_MINITEMS))
  result.fontFamily             = gCtx.current.fontFamily
  result.fontPointSize          = gCtx.current.fontPointSize
  result.tickerWidth            = gCtx.current.tickerWidth
  result.oldAfterDays           = max(0, getSpinInt(hwnd, IDC_OLDDAYS))
  result.oldAfterHours          = max(0, getSpinInt(hwnd, IDC_OLDHOURS))
  let opacityPos = SendMessageW(GetDlgItem(hwnd, IDC_OPACITY), TBM_GETPOS, 0, 0)
  result.windowOpacity          = clamp(opacityPos.int, 10, 100).float / 100.0
  result.removeOldItems         = getCheckBox(hwnd, IDC_REMOVEOLD)
  let timestampSel = SendMessageW(GetDlgItem(hwnd, IDC_TIMESTAMP), CB_GETCURSEL, 0, 0).int
  result.timestampMode          = TimestampMode(clamp(timestampSel, 0, ord(high(TimestampMode))))
  result.alwaysOnTop            = getCheckBox(hwnd, IDC_ONTOP)
  let themeSel = SendMessageW(GetDlgItem(hwnd, IDC_THEME), CB_GETCURSEL, 0, 0).int
  result.themeKind              = ThemeKind(clamp(themeSel, 0, ord(high(ThemeKind))))

proc populateDialog(hwnd: HWND) =
  let cfg = gCtx.current
  SetWindowTextW(GetDlgItem(hwnd, IDC_REFRESH),  newWideCString($cfg.refreshIntervalMinutes))
  SetWindowTextW(GetDlgItem(hwnd, IDC_SPEED),    newWideCString($cfg.scrollSpeedPxPerSec))
  SetWindowTextW(GetDlgItem(hwnd, IDC_MAXITEMS), newWideCString($cfg.maxItemsPerFeed))
  SetWindowTextW(GetDlgItem(hwnd, IDC_MINITEMS), newWideCString($cfg.minItemsPerFeed))
  let fontLabel = (if cfg.fontFamily.len > 0: cfg.fontFamily else: "Segoe UI") &
                ", " & $cfg.fontPointSize & "pt"
  SetWindowTextW(GetDlgItem(hwnd, IDC_FONTEDIT), newWideCString(fontLabel))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDDAYS),  newWideCString($cfg.oldAfterDays))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDHOURS), newWideCString($cfg.oldAfterHours))
  let opacityPercent = clamp(int(cfg.windowOpacity * 100.0 + 0.5), 10, 100)
  let sliderHwnd = GetDlgItem(hwnd, IDC_OPACITY)
  discard SendMessageW(sliderHwnd, TBM_SETRANGE, WPARAM(1), LPARAM(MAKELONG(10, 100)))
  discard SendMessageW(sliderHwnd, TBM_SETPOS,   WPARAM(1), LPARAM(opacityPercent))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($opacityPercent))
  setCheckBox(hwnd, IDC_REMOVEOLD, cfg.removeOldItems)
  discard SendMessageW(GetDlgItem(hwnd, IDC_TIMESTAMP), CB_SETCURSEL, WPARAM(ord(cfg.timestampMode)), 0)
  discard SendMessageW(GetDlgItem(hwnd, IDC_THEME), CB_SETCURSEL, WPARAM(ord(cfg.themeKind)), 0)
  setCheckBox(hwnd, IDC_ONTOP, cfg.alwaysOnTop)

proc settingsWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                      lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    # Grid: labels at L, controls at EX, everything inside a 16px padding
    # (client width is WND_W minus the ~16px frame).
    let labelX = 16'i32; let labelWidth = 150'i32; let editX = 170'i32; let rightEdge = 408'i32
    let numWidth = 80'i32
    var rowY: int32 = 16

    makeLabel(hwnd, tr("Feeds:"), labelX, rowY + 3, labelWidth, 20)
    makeButton(hwnd, tr("Manage Feeds..."), editX, rowY - 1, 130, 26, IDC_FEEDMGR); rowY += 34
    makeLabel(hwnd, tr("Refresh interval (min):"), labelX, rowY + 3, labelWidth, 20)
    discard makeEdit(hwnd, "", editX, rowY, numWidth, 22, IDC_REFRESH); rowY += 34
    makeLabel(hwnd, tr("Scroll speed (px/sec):"), labelX, rowY + 3, labelWidth, 20)
    discard makeEdit(hwnd, "", editX, rowY, numWidth, 22, IDC_SPEED); rowY += 34
    makeLabel(hwnd, tr("Max items per feed:"), labelX, rowY + 3, labelWidth, 20)
    discard makeEdit(hwnd, "", editX, rowY, numWidth, 22, IDC_MAXITEMS); rowY += 34
    makeLabel(hwnd, tr("Min items per feed:"), labelX, rowY + 3, labelWidth, 20)
    discard makeEdit(hwnd, "", editX, rowY, numWidth, 22, IDC_MINITEMS); rowY += 34
    makeLabel(hwnd, tr("Font:"), labelX, rowY + 3, labelWidth, 20)
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL or ES_READONLY),
      editX, rowY, rightEdge - editX - 88, 22, hwnd, HMENU(IDC_FONTEDIT), GetModuleHandleW(nil), nil)
    makeButton(hwnd, tr("Change..."), rightEdge - 80, rowY - 1, 80, 24, IDC_FONTBTN); rowY += 34
    makeLabel(hwnd, tr("Dim after:"), labelX, rowY + 3, labelWidth, 20)
    discard makeEdit(hwnd, "", editX, rowY, 50, 22, IDC_OLDDAYS)
    makeLabel(hwnd, tr("days"), editX + 58, rowY + 3, 34, 20)
    discard makeEdit(hwnd, "", editX + 100, rowY, 50, 22, IDC_OLDHOURS)
    makeLabel(hwnd, tr("hours"), editX + 158, rowY + 3, 40, 20); rowY += 34
    discard makeSwitch(hwnd, tr("Remove old items"), labelX, editX, rowY, IDC_REMOVEOLD, false); rowY += 34
    makeLabel(hwnd, tr("Opacity:"), labelX, rowY + 3, labelWidth, 20)
    discard CreateWindowExW(DWORD(0), "msctls_trackbar32", "",
      DWORD(WS_CHILD or WS_VISIBLE or TBS_AUTOTICKS),
      editX - 6, rowY, 186, 24, hwnd, HMENU(IDC_OPACITY), GetModuleHandleW(nil), nil)
    # number right-aligned against a fixed "%" so 99 -> 100 doesn't shift the % sign
    discard CreateWindowExW(DWORD(0), "STATIC", "90",
      DWORD(WS_CHILD or WS_VISIBLE or SS_RIGHT),
      editX + 186, rowY + 3, 30, 20, hwnd, HMENU(IDC_OPACITYLBL), GetModuleHandleW(nil), nil)
    makeLabel(hwnd, "%", editX + 218, rowY + 3, 16, 20)
    rowY += 38
    makeLabel(hwnd, tr("Theme:"), labelX, rowY + 3, labelWidth, 20)
    let themeCombo = CreateWindowExW(DWORD(0), "COMBOBOX", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or CBS_DROPDOWNLIST),
      editX, rowY, 150, 120, hwnd, HMENU(IDC_THEME), GetModuleHandleW(nil), nil)
    for item in [tr("System Default"), tr("Dark Minimal"), tr("Paper & Ink"), tr("Cyberpunk"), tr("Custom")]:
      let wideItem = newWideCString(item)
      discard SendMessageW(themeCombo, CB_ADDSTRING, 0, cast[LPARAM](unsafeAddr wideItem[0]))
    rowY += 34
    makeLabel(hwnd, tr("Timestamp display:"), labelX, rowY + 3, labelWidth, 20)
    let timestampCombo = CreateWindowExW(DWORD(0), "COMBOBOX", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or CBS_DROPDOWNLIST),
      editX, rowY, 150, 120, hwnd, HMENU(IDC_TIMESTAMP), GetModuleHandleW(nil), nil)
    for item in [tr("None"), tr("Added time"), tr("Publish time")]:
      let wideItem = newWideCString(item)
      discard SendMessageW(timestampCombo, CB_ADDSTRING, 0, cast[LPARAM](unsafeAddr wideItem[0]))
    rowY += 34
    discard makeSwitch(hwnd, tr("Always on top"), labelX, editX, rowY, IDC_ONTOP, true); rowY += 44
    # Windows order: OK, Cancel, Apply; Advanced sits alone on the left.
    makeButton(hwnd, tr("Advanced..."), labelX,       rowY, 100, 28, IDC_ADVANCED)
    makeButton(hwnd, tr("OK"),         rightEdge - 256, rowY,  80, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"),     rightEdge - 168, rowY,  80, 28, IDC_CANCEL)
    makeButton(hwnd, tr("Apply"),      rightEdge -  80, rowY,  80, 28, IDC_APPLY)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    populateDialog(hwnd)
    result = 0

  of WM_HSCROLL:
    let sliderHwnd = GetDlgItem(hwnd, IDC_OPACITY)
    if HWND(lParam) == sliderHwnd:
      let sliderPos = SendMessageW(sliderHwnd, TBM_GETPOS, 0, 0)
      SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($sliderPos.int))
      if not gCtx.onPreview.isNil:
        gCtx.onPreview(readDialogToConfig(hwnd))
    result = 0

  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_THEME and HIWORD(wParam) == CBN_SELCHANGE:
      # a preset's colours go into the custom colour fields; the ticker and the
      # dialogs follow at once (Cancel restores the original config)
      gCtx.current = readDialogToConfig(hwnd)
      applyThemePreset(gCtx.current.themeKind, gCtx.current)
      if not gCtx.onPreview.isNil: gCtx.onPreview(gCtx.current)
      retheme(hwnd)
    elif ctrlId == IDC_FONTBTN:
      var logFont: LOGFONTW
      let famWide = newWideCString(
        if gCtx.current.fontFamily.len > 0: gCtx.current.fontFamily else: "Segoe UI")
      copyMem(addr logFont.lfFaceName[0], unsafeAddr famWide[0],
              min(famWide.len + 1, LF_FACESIZE) * sizeof(WCHAR))
      let hdc = GetDC(hwnd)
      logFont.lfHeight = -MulDiv(gCtx.current.fontPointSize.int32,
                             GetDeviceCaps(hdc, LOGPIXELSY), 72)
      discard ReleaseDC(hwnd, hdc)
      var chooseFontOpts: TCHOOSEFONTW
      chooseFontOpts.lStructSize = DWORD(sizeof(TCHOOSEFONTW))
      chooseFontOpts.hwndOwner   = hwnd
      chooseFontOpts.lpLogFont   = addr logFont
      chooseFontOpts.Flags       = DWORD(CF_SCREENFONTS or CF_INITTOLOGFONTSTRUCT or CF_NOVERTFONTS or
                        CF_ENABLEHOOK)
      chooseFontOpts.lpfnHook    = darkDialogHook
      if ChooseFontW(addr chooseFontOpts) != 0:
        var fontName = ""
        for idx in 0 ..< LF_FACESIZE:
          if logFont.lfFaceName[idx] == 0: break
          let codeUnit = logFont.lfFaceName[idx].int
          if codeUnit < 0x80: fontName.add(char(codeUnit))
          elif codeUnit < 0x800:
            fontName.add(char(0xC0 or (codeUnit shr 6))); fontName.add(char(0x80 or (codeUnit and 0x3F)))
          else:
            fontName.add(char(0xE0 or (codeUnit shr 12)))
            fontName.add(char(0x80 or ((codeUnit shr 6) and 0x3F)))
            fontName.add(char(0x80 or (codeUnit and 0x3F)))
        let pointSize = max(6, chooseFontOpts.iPointSize div 10)
        gCtx.current.fontFamily    = fontName
        gCtx.current.fontPointSize = pointSize
        SetWindowTextW(GetDlgItem(hwnd, IDC_FONTEDIT),
                       newWideCString(fontName & ", " & $pointSize & "pt"))
    elif ctrlId == IDC_FEEDMGR:
      gCtx.current = readDialogToConfig(hwnd)
      var feeds = gCtx.current.feeds
      var globalFilters = gCtx.current.globalFilters
      var highlightKeywords = gCtx.current.highlightKeywords
      if showFeedManagerDialog(hwnd, feeds, globalFilters, highlightKeywords, gCtx.current.feedTimeoutSec,
                               gCtx.current.userAgent, gCtx.current.proxyServer):
        gCtx.current.feeds = feeds
        gCtx.current.globalFilters = globalFilters
        gCtx.current.highlightKeywords = highlightKeywords
        populateDialog(hwnd)
    elif ctrlId == IDC_ADVANCED:
      gCtx.current = readDialogToConfig(hwnd)   # the dialog sees the current Theme choice
      applyThemePreset(gCtx.current.themeKind, gCtx.current)   # swatches show the active preset colours
      if showAdvancedSettingsDialog(hwnd, gCtx.current):
        populateDialog(hwnd)   # also flips the Theme dropdown to Custom after a colour edit
        if not gCtx.onPreview.isNil: gCtx.onPreview(gCtx.current)
        retheme(hwnd)
    elif ctrlId == IDC_APPLY:
      let newCfg = readDialogToConfig(hwnd)
      gCtx.original = newCfg   # update baseline so Cancel won't revert past this point
      gCtx.current  = newCfg
      gCtx.onSave(newCfg)
    elif ctrlId == IDC_OK:
      let newCfg = readDialogToConfig(hwnd)
      gCtx.onSave(newCfg)
      DestroyWindow(hwnd)
      gDlgHwnd = 0
    elif ctrlId == IDC_CANCEL:
      gCtx.onSave(gCtx.original)
      DestroyWindow(hwnd)
      gDlgHwnd = 0
    result = 0

  of WM_CLOSE:
    gCtx.onSave(gCtx.original)
    DestroyWindow(hwnd)
    gDlgHwnd = 0
    result = 0

  of WM_DESTROY:
    gDlgHwnd = 0
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showSettingsDialog*(owner: HWND, cfg: Config,
                          onSave:    proc(cfg: Config) {.closure.},
                          onPreview: proc(cfg: Config) {.closure.} = nil) =
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  InitCommonControls()
  registerDialogClass(DLG_CLASS, settingsWndProc)
  gCtx = SettingsCtx(original: cfg, current: cfg, onSave: onSave, onPreview: onPreview)
  gDlgHwnd = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    tr("Midashigawa Settings"),
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    owner, 0, GetModuleHandleW(nil), nil)
