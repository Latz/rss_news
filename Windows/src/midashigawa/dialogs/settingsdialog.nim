## Programmatic Win32 settings dialog. Mirrors the Wayland version's field
## set. Calls onSave with the updated Config on OK; calls it with the
## original config on Cancel so the caller can revert any live preview.

import winim/lean
import winim/inc/commdlg
import std/strutils
import ../config
import ../theme
import ./wincontrols
import ./advanceddialog
import ./feedmanager

proc InitCommonControls() {.stdcall, dynlib: "comctl32.dll", importc.}



const
  DLG_CLASS  = "DTSettings"
  WND_W      = 440
  WND_H      = 528

  # Control IDs
  IDC_FEEDSUM    = 2001
  IDC_FEEDMGR    = 2023
  IDC_REFRESH    = 2002
  IDC_SPEED      = 2003
  IDC_MAXITEMS   = 2004
  IDC_FONTBTN    = 2006   # "Change..." button next to the read-only font edit
  IDC_FONTEDIT   = 2020
  IDC_ADVANCED   = 2019
  IDC_OLDDAYS    = 2009
  IDC_OLDHOURS   = 2010
  IDC_REMOVEOLD  = 2011
  IDC_ONTOP      = 2013
  IDC_OPACITY    = 2014
  IDC_OPACITYLBL = 2015
  IDC_APPLY      = 2016
  IDC_TIMESTAMP  = 2017
  IDC_THEME      = 2021
  IDC_OK         = IDOK
  IDC_CANCEL     = IDCANCEL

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
  result.fontFamily             = gCtx.current.fontFamily
  result.fontPointSize          = gCtx.current.fontPointSize
  result.tickerWidth            = gCtx.current.tickerWidth
  result.oldAfterDays           = max(0, getSpinInt(hwnd, IDC_OLDDAYS))
  result.oldAfterHours          = max(0, getSpinInt(hwnd, IDC_OLDHOURS))
  let opPos = SendMessageW(GetDlgItem(hwnd, IDC_OPACITY), TBM_GETPOS, 0, 0)
  result.windowOpacity          = clamp(opPos.int, 10, 100).float / 100.0
  result.removeOldItems         = getCheckBox(hwnd, IDC_REMOVEOLD)
  let tsSel = SendMessageW(GetDlgItem(hwnd, IDC_TIMESTAMP), CB_GETCURSEL, 0, 0).int
  result.timestampMode          = TimestampMode(clamp(tsSel, 0, ord(high(TimestampMode))))
  result.alwaysOnTop            = getCheckBox(hwnd, IDC_ONTOP)
  let thSel = SendMessageW(GetDlgItem(hwnd, IDC_THEME), CB_GETCURSEL, 0, 0).int
  result.themeKind              = ThemeKind(clamp(thSel, 0, ord(high(ThemeKind))))

proc populateDialog(hwnd: HWND) =
  let cfg = gCtx.current
  SetWindowTextW(GetDlgItem(hwnd, IDC_FEEDSUM), newWideCString(feedSummary(cfg.feeds)))
  SetWindowTextW(GetDlgItem(hwnd, IDC_REFRESH),  newWideCString($cfg.refreshIntervalMinutes))
  SetWindowTextW(GetDlgItem(hwnd, IDC_SPEED),    newWideCString($cfg.scrollSpeedPxPerSec))
  SetWindowTextW(GetDlgItem(hwnd, IDC_MAXITEMS), newWideCString($cfg.maxItemsPerFeed))
  let fontLbl = (if cfg.fontFamily.len > 0: cfg.fontFamily else: "Segoe UI") &
                ", " & $cfg.fontPointSize & "pt"
  SetWindowTextW(GetDlgItem(hwnd, IDC_FONTEDIT), newWideCString(fontLbl))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDDAYS),  newWideCString($cfg.oldAfterDays))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDHOURS), newWideCString($cfg.oldAfterHours))
  let opPct = clamp(int(cfg.windowOpacity * 100.0 + 0.5), 10, 100)
  let slHwnd = GetDlgItem(hwnd, IDC_OPACITY)
  discard SendMessageW(slHwnd, TBM_SETRANGE, WPARAM(1), LPARAM(MAKELONG(10, 100)))
  discard SendMessageW(slHwnd, TBM_SETPOS,   WPARAM(1), LPARAM(opPct))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($opPct))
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
    let L = 16'i32; let LW = 150'i32; let EX = 170'i32; let R = 408'i32
    let NumW = 80'i32
    var y: int32 = 16

    makeLabel(hwnd, "Feeds:", L, y + 3, LW, 20)
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL or ES_READONLY),
      EX, y, R - EX, 22, hwnd, HMENU(IDC_FEEDSUM), GetModuleHandleW(nil), nil)
    y += 30
    makeButton(hwnd, "Manage Feeds...", EX, y, 130, 26, IDC_FEEDMGR); y += 38
    makeLabel(hwnd, "Refresh interval (min):", L, y + 3, LW, 20)
    discard makeEdit(hwnd, "", EX, y, NumW, 22, IDC_REFRESH); y += 34
    makeLabel(hwnd, "Scroll speed (px/sec):", L, y + 3, LW, 20)
    discard makeEdit(hwnd, "", EX, y, NumW, 22, IDC_SPEED); y += 34
    makeLabel(hwnd, "Max items per feed:", L, y + 3, LW, 20)
    discard makeEdit(hwnd, "", EX, y, NumW, 22, IDC_MAXITEMS); y += 34
    makeLabel(hwnd, "Font:", L, y + 3, LW, 20)
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL or ES_READONLY),
      EX, y, R - EX - 88, 22, hwnd, HMENU(IDC_FONTEDIT), GetModuleHandleW(nil), nil)
    makeButton(hwnd, "Change...", R - 80, y - 1, 80, 24, IDC_FONTBTN); y += 34
    makeLabel(hwnd, "Dim after:", L, y + 3, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 50, 22, IDC_OLDDAYS)
    makeLabel(hwnd, "days", EX + 58, y + 3, 34, 20)
    discard makeEdit(hwnd, "", EX + 100, y, 50, 22, IDC_OLDHOURS)
    makeLabel(hwnd, "hours", EX + 158, y + 3, 40, 20); y += 34
    discard makeSwitch(hwnd, "Remove old items", L, EX, y, IDC_REMOVEOLD, false); y += 34
    makeLabel(hwnd, "Opacity:", L, y + 3, LW, 20)
    discard CreateWindowExW(DWORD(0), "msctls_trackbar32", "",
      DWORD(WS_CHILD or WS_VISIBLE or TBS_AUTOTICKS),
      EX - 6, y, 186, 24, hwnd, HMENU(IDC_OPACITY), GetModuleHandleW(nil), nil)
    # number right-aligned against a fixed "%" so 99 -> 100 doesn't shift the % sign
    discard CreateWindowExW(DWORD(0), "STATIC", "90",
      DWORD(WS_CHILD or WS_VISIBLE or SS_RIGHT),
      EX + 186, y + 3, 30, 20, hwnd, HMENU(IDC_OPACITYLBL), GetModuleHandleW(nil), nil)
    makeLabel(hwnd, "%", EX + 218, y + 3, 16, 20)
    y += 38
    makeLabel(hwnd, "Theme:", L, y + 3, LW, 20)
    let cbTheme = CreateWindowExW(DWORD(0), "COMBOBOX", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or CBS_DROPDOWNLIST),
      EX, y, 150, 120, hwnd, HMENU(IDC_THEME), GetModuleHandleW(nil), nil)
    for item in ["System Default", "Dark Minimal", "Paper & Ink", "Cyberpunk", "Custom"]:
      let w = newWideCString(item)
      discard SendMessageW(cbTheme, CB_ADDSTRING, 0, cast[LPARAM](unsafeAddr w[0]))
    y += 34
    makeLabel(hwnd, "Timestamp display:", L, y + 3, LW, 20)
    let cbTs = CreateWindowExW(DWORD(0), "COMBOBOX", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or CBS_DROPDOWNLIST),
      EX, y, 150, 120, hwnd, HMENU(IDC_TIMESTAMP), GetModuleHandleW(nil), nil)
    for item in ["None", "Added time", "Publish time"]:
      let w = newWideCString(item)
      discard SendMessageW(cbTs, CB_ADDSTRING, 0, cast[LPARAM](unsafeAddr w[0]))
    y += 34
    discard makeSwitch(hwnd, "Always on top", L, EX, y, IDC_ONTOP, true); y += 44
    # Windows order: OK, Cancel, Apply; Advanced sits alone on the left.
    makeButton(hwnd, "Advanced...", L,           y, 100, 28, IDC_ADVANCED)
    makeButton(hwnd, "OK",         R - 256,      y,  80, 28, IDC_OK)
    makeButton(hwnd, "Cancel",     R - 168,      y,  80, 28, IDC_CANCEL)
    makeButton(hwnd, "Apply",      R -  80,      y,  80, 28, IDC_APPLY)
    applyModernStyle(hwnd)
    populateDialog(hwnd)
    result = 0

  of WM_HSCROLL:
    let slHwnd = GetDlgItem(hwnd, IDC_OPACITY)
    if HWND(lParam) == slHwnd:
      let pos = SendMessageW(slHwnd, TBM_GETPOS, 0, 0)
      SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($pos.int))
      if not gCtx.onPreview.isNil:
        gCtx.onPreview(readDialogToConfig(hwnd))
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_THEME and HIWORD(wParam) == CBN_SELCHANGE:
      # a preset's colours go into the custom colour fields; the ticker and the
      # dialogs follow at once (Cancel restores the original config)
      gCtx.current = readDialogToConfig(hwnd)
      applyThemePreset(gCtx.current.themeKind, gCtx.current)
      if not gCtx.onPreview.isNil: gCtx.onPreview(gCtx.current)
      retheme(hwnd)
    elif id == IDC_FONTBTN:
      var lf: LOGFONTW
      let famWide = newWideCString(
        if gCtx.current.fontFamily.len > 0: gCtx.current.fontFamily else: "Segoe UI")
      copyMem(addr lf.lfFaceName[0], unsafeAddr famWide[0],
              min(famWide.len + 1, LF_FACESIZE) * sizeof(WCHAR))
      let hdc = GetDC(hwnd)
      lf.lfHeight = -MulDiv(gCtx.current.fontPointSize.int32,
                             GetDeviceCaps(hdc, LOGPIXELSY), 72)
      discard ReleaseDC(hwnd, hdc)
      var cf: TCHOOSEFONTW
      cf.lStructSize = DWORD(sizeof(TCHOOSEFONTW))
      cf.hwndOwner   = hwnd
      cf.lpLogFont   = addr lf
      cf.Flags       = DWORD(CF_SCREENFONTS or CF_INITTOLOGFONTSTRUCT or CF_NOVERTFONTS or
                        CF_ENABLEHOOK)
      cf.lpfnHook    = darkDialogHook
      if ChooseFontW(addr cf) != 0:
        var fam = ""
        for i in 0 ..< LF_FACESIZE:
          if lf.lfFaceName[i] == 0: break
          let c = lf.lfFaceName[i].int
          if c < 0x80: fam.add(char(c))
          elif c < 0x800:
            fam.add(char(0xC0 or (c shr 6))); fam.add(char(0x80 or (c and 0x3F)))
          else:
            fam.add(char(0xE0 or (c shr 12)))
            fam.add(char(0x80 or ((c shr 6) and 0x3F)))
            fam.add(char(0x80 or (c and 0x3F)))
        let pt = max(6, cf.iPointSize div 10)
        gCtx.current.fontFamily    = fam
        gCtx.current.fontPointSize = pt
        SetWindowTextW(GetDlgItem(hwnd, IDC_FONTEDIT),
                       newWideCString(fam & ", " & $pt & "pt"))
    elif id == IDC_FEEDMGR:
      gCtx.current = readDialogToConfig(hwnd)
      var feeds = gCtx.current.feeds
      if showFeedManagerDialog(hwnd, feeds, gCtx.current.feedTimeoutSec,
                               gCtx.current.userAgent, gCtx.current.proxyServer):
        gCtx.current.feeds = feeds
        populateDialog(hwnd)
    elif id == IDC_ADVANCED:
      gCtx.current = readDialogToConfig(hwnd)   # the dialog sees the current Theme choice
      applyThemePreset(gCtx.current.themeKind, gCtx.current)   # swatches show the active preset colours
      if showAdvancedSettingsDialog(hwnd, gCtx.current):
        populateDialog(hwnd)   # also flips the Theme dropdown to Custom after a colour edit
        if not gCtx.onPreview.isNil: gCtx.onPreview(gCtx.current)
        retheme(hwnd)
    elif id == IDC_APPLY:
      let newCfg = readDialogToConfig(hwnd)
      gCtx.original = newCfg   # update baseline so Cancel won't revert past this point
      gCtx.current  = newCfg
      gCtx.onSave(newCfg)
      retheme(hwnd)
    elif id == IDC_OK:
      let newCfg = readDialogToConfig(hwnd)
      gCtx.onSave(newCfg)
      DestroyWindow(hwnd)
      gDlgHwnd = 0
    elif id == IDC_CANCEL:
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

proc registerSettingsClass() =
  InitCommonControls()
  var wc: WNDCLASSEXW
  wc.cbSize      = UINT(sizeof(WNDCLASSEXW))
  wc.style       = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc = settingsWndProc
  wc.hInstance   = GetModuleHandleW(nil)
  wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
  let wsClass    = +$DLG_CLASS
  wc.lpszClassName = wsClass
  wc.hCursor     = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)

var classRegistered = false

proc showSettingsDialog*(owner: HWND, cfg: Config,
                          onSave:    proc(cfg: Config) {.closure.},
                          onPreview: proc(cfg: Config) {.closure.} = nil) =
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  if not classRegistered:
    registerSettingsClass()
    classRegistered = true
  gCtx = SettingsCtx(original: cfg, current: cfg, onSave: onSave, onPreview: onPreview)
  gDlgHwnd = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    "Midashigawa Settings",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    owner, 0, GetModuleHandleW(nil), nil)
  discard SetWindowPos(gDlgHwnd, HWND_TOPMOST, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE)
