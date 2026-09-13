## Programmatic Win32 settings dialog. Mirrors the Wayland version's field
## set. Calls onSave with the updated Config on OK; calls it with the
## original config on Cancel so the caller can revert any live preview.

import winim
import winim/inc/commdlg
import std/[strutils]
import ./config

proc InitCommonControls() {.stdcall, dynlib: "comctl32.dll", importc.}

# ── dark mode ─────────────────────────────────────────────────────────────────

const
  DWMWA_USE_IMMERSIVE_DARK_MODE = 20'u32
  DARK_BG  = COLORREF(0x001E1E1E)   # RGB(30,30,30)  dialog background
  DARK_MID = COLORREF(0x00323232)   # RGB(50,50,50)  edit fields
  DARK_FG  = COLORREF(0x00E6E6E6)   # RGB(230,230,230) text

# Persistent wide strings — avoids passing a GC-managed temporary to a C
# function, which could be collected before the callee reads the pointer.
var wsNoTheme {.global.} = newWideCString("")

# Persistent brushes — WM_CTLCOLOR* must return a brush that stays alive
# until the next paint; creating one per message and immediately freeing
# it causes use-after-free in the control's renderer.
var gBrBg   {.global.}: HBRUSH
var gBrEdit {.global.}: HBRUSH

proc ensureDarkBrushes() =
  if gBrBg   == HBRUSH(0): gBrBg   = CreateSolidBrush(DARK_BG)
  if gBrEdit == HBRUSH(0): gBrEdit = CreateSolidBrush(DARK_MID)

proc optInDarkMode() =
  # SetPreferredAppMode(ForceDark=2) via uxtheme ordinal 138.
  # Do NOT call RefreshImmersiveColorPolicyState here — that broadcasts
  # WM_THEMECHANGED process-wide and invalidates the ticker's layered surface.
  type SetPrefProc = proc(mode: int32): int32 {.stdcall.}
  let lib = LoadLibraryW("uxtheme.dll")
  if lib == HMODULE(0): return
  let fn = GetProcAddress(lib, cast[LPCSTR](138))
  if fn != nil: discard cast[SetPrefProc](fn)(2)
  discard FreeLibrary(lib)

proc darkChildCallback(child: HWND, lp: LPARAM): WINBOOL {.stdcall.} =
  # Strip visual styles so WM_CTLCOLOR* from the parent is respected.
  # wsNoTheme is a persistent module-level WideCString — safe across the call.
  discard SetWindowTheme(child, wsNoTheme, wsNoTheme)
  discard InvalidateRect(child, nil, TRUE)
  result = TRUE

const
  DLG_CLASS  = "DTSettings"
  WND_W      = 420
  WND_H      = 590

  # Control IDs
  IDC_FEEDS      = 2001
  IDC_REFRESH    = 2002
  IDC_SPEED      = 2003
  IDC_MAXITEMS   = 2004
  IDC_TIMEOUT    = 2005
  IDC_FONTBTN    = 2006   # "Choose Font…" button — replaces separate family+size edits
  IDC_WIDTH      = 2008
  IDC_OLDDAYS    = 2009
  IDC_OLDHOURS   = 2010
  IDC_REMOVEOLD  = 2011
  IDC_CLICKTHRU  = 2012
  IDC_ONTOP      = 2013
  IDC_OPACITY    = 2014
  IDC_OPACITYLBL = 2015
  IDC_APPLY      = 2016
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

proc getEditText(hwnd: HWND, id: int): string =
  let h = GetDlgItem(hwnd, id.int32)
  let len = GetWindowTextLengthW(h) + 1
  var buf = newSeq[WCHAR](len)
  discard GetWindowTextW(h, cast[LPWSTR](addr buf[0]), len.int32)
  result = ""
  for w in buf:
    if w == 0: break
    result.add(char(w.int and 0xFF))  # ASCII range only for these fields

proc getEditTextW(hwnd: HWND, id: int): string =
  let h = GetDlgItem(hwnd, id.int32)
  let len = GetWindowTextLengthW(h) + 1
  var buf = newSeq[WCHAR](len + 1)
  discard GetWindowTextW(h, cast[LPWSTR](addr buf[0]), (len + 1).int32)
  # Convert WCHAR array to UTF-8 Nim string
  var utf8: string = ""
  var i = 0
  while i < buf.len and buf[i] != 0:
    let c = buf[i].int
    if c < 0x80:
      utf8.add(char(c))
    elif c < 0x800:
      utf8.add(char(0xC0 or (c shr 6)))
      utf8.add(char(0x80 or (c and 0x3F)))
    else:
      utf8.add(char(0xE0 or (c shr 12)))
      utf8.add(char(0x80 or ((c shr 6) and 0x3F)))
      utf8.add(char(0x80 or (c and 0x3F)))
    inc i
  result = utf8

proc getCheckBox(hwnd: HWND, id: int): bool =
  SendDlgItemMessageW(hwnd, id.int32, BM_GETCHECK, 0, 0) == BST_CHECKED

proc getSpinInt(hwnd: HWND, id: int): int =
  try: parseInt(getEditText(hwnd, id))
  except: 0

proc readDialogToConfig(hwnd: HWND): Config =
  result = gCtx.current
  # Feeds: one URL per line in the multiline edit
  let feedsRaw = getEditTextW(hwnd, IDC_FEEDS)
  result.feeds = @[]
  for line in feedsRaw.splitLines():
    let s = line.strip()
    if s.len > 0:
      result.feeds.add(s)
  result.refreshIntervalMinutes = max(1, getSpinInt(hwnd, IDC_REFRESH))
  result.scrollSpeedPxPerSec    = max(1, getSpinInt(hwnd, IDC_SPEED))
  result.maxItemsPerFeed        = max(1, getSpinInt(hwnd, IDC_MAXITEMS))
  result.feedTimeoutSec         = max(1, getSpinInt(hwnd, IDC_TIMEOUT))
  result.fontFamily             = gCtx.current.fontFamily
  result.fontPointSize          = gCtx.current.fontPointSize
  result.tickerWidth            = max(100, getSpinInt(hwnd, IDC_WIDTH))
  result.oldAfterDays           = max(0, getSpinInt(hwnd, IDC_OLDDAYS))
  result.oldAfterHours          = max(0, getSpinInt(hwnd, IDC_OLDHOURS))
  let opPos = SendMessageW(GetDlgItem(hwnd, IDC_OPACITY), TBM_GETPOS, 0, 0)
  result.windowOpacity          = clamp(opPos.int, 10, 100).float / 100.0
  result.removeOldItems         = getCheckBox(hwnd, IDC_REMOVEOLD)
  result.clickThrough           = getCheckBox(hwnd, IDC_CLICKTHRU)
  result.alwaysOnTop            = getCheckBox(hwnd, IDC_ONTOP)

proc makeLabel(parent: HWND, text: string, x, y, w, h: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", text,
    DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
    x, y, w, h, parent, 0, GetModuleHandleW(nil), nil)

proc makeEdit(parent: HWND, text: string, x, y, w, h, id: int32,
              multiline = false): HWND =
  let multiStyle = if multiline: ES_MULTILINE or ES_WANTRETURN or WS_VSCROLL or ES_AUTOVSCROLL else: 0
  let style = DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or ES_AUTOHSCROLL or multiStyle)
  result = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", text,
    style, x, y, w, h, parent, HMENU(id),
    GetModuleHandleW(nil), nil)

proc makeCheck(parent: HWND, text: string, x, y, w, h, id: int32,
               checked: bool): HWND =
  let hw = CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_AUTOCHECKBOX),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)
  discard SendMessageW(hw, BM_SETCHECK, if checked: BST_CHECKED else: BST_UNCHECKED, 0)
  hw

proc makeButton(parent: HWND, text: string, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

proc populateDialog(hwnd: HWND) =
  let cfg = gCtx.current
  # Feed URLs: join with CRLF for Windows multiline edit
  let feedsText = cfg.feeds.join("\r\n")
  SetWindowTextW(GetDlgItem(hwnd, IDC_FEEDS), newWideCString(feedsText))
  SetWindowTextW(GetDlgItem(hwnd, IDC_REFRESH),  newWideCString($cfg.refreshIntervalMinutes))
  SetWindowTextW(GetDlgItem(hwnd, IDC_SPEED),    newWideCString($cfg.scrollSpeedPxPerSec))
  SetWindowTextW(GetDlgItem(hwnd, IDC_MAXITEMS), newWideCString($cfg.maxItemsPerFeed))
  SetWindowTextW(GetDlgItem(hwnd, IDC_TIMEOUT),  newWideCString($cfg.feedTimeoutSec))
  let fontLbl = (if cfg.fontFamily.len > 0: cfg.fontFamily else: "Segoe UI") &
                ", " & $cfg.fontPointSize & "pt"
  SetWindowTextW(GetDlgItem(hwnd, IDC_FONTBTN),  newWideCString(fontLbl))
  SetWindowTextW(GetDlgItem(hwnd, IDC_WIDTH),    newWideCString($cfg.tickerWidth))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDDAYS),  newWideCString($cfg.oldAfterDays))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OLDHOURS), newWideCString($cfg.oldAfterHours))
  let opPct = clamp(int(cfg.windowOpacity * 100.0 + 0.5), 10, 100)
  let slHwnd = GetDlgItem(hwnd, IDC_OPACITY)
  discard SendMessageW(slHwnd, TBM_SETRANGE, WPARAM(1), LPARAM(MAKELONG(10, 100)))
  discard SendMessageW(slHwnd, TBM_SETPOS,   WPARAM(1), LPARAM(opPct))
  SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($opPct & "%"))
  SendMessageW(GetDlgItem(hwnd, IDC_REMOVEOLD), BM_SETCHECK,
    if cfg.removeOldItems: BST_CHECKED else: BST_UNCHECKED, 0)
  SendMessageW(GetDlgItem(hwnd, IDC_CLICKTHRU), BM_SETCHECK,
    if cfg.clickThrough: BST_CHECKED else: BST_UNCHECKED, 0)
  SendMessageW(GetDlgItem(hwnd, IDC_ONTOP), BM_SETCHECK,
    if cfg.alwaysOnTop: BST_CHECKED else: BST_UNCHECKED, 0)

proc settingsWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                      lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    discard SetWindowTheme(hwnd, wsNoTheme, wsNoTheme)
    let L = 10'i32; let LW = 130'i32; let EX = 150'i32; let EW = 250'i32
    var y: int32 = 10

    makeLabel(hwnd, "Feed URLs (one per line):", L, y, LW, 16); y += 16
    discard makeEdit(hwnd, "", L, y, EX + EW - L, 100, IDC_FEEDS, multiline = true); y += 108
    makeLabel(hwnd, "Refresh interval (min):", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_REFRESH); y += 28
    makeLabel(hwnd, "Scroll speed (px/sec):", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_SPEED); y += 28
    makeLabel(hwnd, "Max items per feed:", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_MAXITEMS); y += 28
    makeLabel(hwnd, "Feed timeout (sec):", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_TIMEOUT); y += 28
    makeLabel(hwnd, "Font:", L, y, LW, 20)
    makeButton(hwnd, "Choose Font...", EX, y, 200, 22, IDC_FONTBTN); y += 30
    makeLabel(hwnd, "Window width (px):", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_WIDTH); y += 28
    makeLabel(hwnd, "Dim after days:", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_OLDDAYS); y += 28
    makeLabel(hwnd, "Dim after hours:", L, y, LW, 20)
    discard makeEdit(hwnd, "", EX, y, 60, 20, IDC_OLDHOURS); y += 28
    makeLabel(hwnd, "Opacity (%):", L, y, LW, 20)
    discard CreateWindowExW(DWORD(0), "msctls_trackbar32", "",
      DWORD(WS_CHILD or WS_VISIBLE or TBS_AUTOTICKS),
      EX, y, 180, 22, hwnd, HMENU(IDC_OPACITY), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "STATIC", "90%",
      DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
      EX + 186, y, 44, 20, hwnd, HMENU(IDC_OPACITYLBL), GetModuleHandleW(nil), nil)
    y += 30
    discard makeCheck(hwnd, "Remove old items instead of dimming", L, y, 360, 20, IDC_REMOVEOLD, false); y += 28
    discard makeCheck(hwnd, "Click-through (ignore mouse input)", L, y, 360, 20, IDC_CLICKTHRU, false); y += 28
    discard makeCheck(hwnd, "Always on top", L, y, 200, 20, IDC_ONTOP, true); y += 36
    makeButton(hwnd, "OK",     WND_W - 270, y, 80, 28, IDC_OK)
    makeButton(hwnd, "Apply",  WND_W - 180, y, 80, 28, IDC_APPLY)
    makeButton(hwnd, "Cancel", WND_W -  90, y, 80, 28, IDC_CANCEL)
    populateDialog(hwnd)
    discard EnumChildWindows(hwnd, darkChildCallback, 0)
    result = 0

  of WM_ERASEBKGND:
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    ensureDarkBrushes()
    discard FillRect(HDC(wParam), addr rc, gBrBg)
    return 1

  of WM_CTLCOLORSTATIC:
    ensureDarkBrushes()
    discard SetTextColor(HDC(wParam), DARK_FG)
    discard SetBkColor(HDC(wParam), DARK_BG)
    return LRESULT(gBrBg)

  of WM_CTLCOLOREDIT:
    ensureDarkBrushes()
    discard SetTextColor(HDC(wParam), DARK_FG)
    discard SetBkColor(HDC(wParam), DARK_MID)
    return LRESULT(gBrEdit)

  of WM_CTLCOLORBTN:
    ensureDarkBrushes()
    discard SetTextColor(HDC(wParam), DARK_FG)
    discard SetBkColor(HDC(wParam), DARK_BG)
    return LRESULT(gBrBg)

  of WM_CTLCOLORSCROLLBAR:
    ensureDarkBrushes()
    return LRESULT(gBrEdit)

  of WM_CTLCOLORLISTBOX:
    ensureDarkBrushes()
    discard SetTextColor(HDC(wParam), DARK_FG)
    discard SetBkColor(HDC(wParam), DARK_MID)
    return LRESULT(gBrEdit)

  of WM_HSCROLL:
    let slHwnd = GetDlgItem(hwnd, IDC_OPACITY)
    if HWND(lParam) == slHwnd:
      let pos = SendMessageW(slHwnd, TBM_GETPOS, 0, 0)
      SetWindowTextW(GetDlgItem(hwnd, IDC_OPACITYLBL), newWideCString($pos.int & "%"))
      if not gCtx.onPreview.isNil:
        gCtx.onPreview(readDialogToConfig(hwnd))
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_FONTBTN:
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
      cf.Flags       = DWORD(CF_SCREENFONTS or CF_INITTOLOGFONTSTRUCT or CF_NOVERTFONTS)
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
        SetWindowTextW(GetDlgItem(hwnd, IDC_FONTBTN),
                       newWideCString(fam & ", " & $pt & "pt"))
    elif id == IDC_APPLY:
      let newCfg = readDialogToConfig(hwnd)
      gCtx.original = newCfg   # update baseline so Cancel won't revert past this point
      gCtx.current  = newCfg
      gCtx.onSave(newCfg)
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
  optInDarkMode()
  InitCommonControls()
  ensureDarkBrushes()
  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = settingsWndProc
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = gBrBg   # dark brush baked in — no flash of light bg
  let wsClass      = +$DLG_CLASS
  wc.lpszClassName = wsClass
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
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
    "DesktopTicker Settings",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    owner, 0, GetModuleHandleW(nil), nil)
  discard SetWindowPos(gDlgHwnd, HWND_TOPMOST, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE)
  var dark = BOOL(1)
  discard DwmSetWindowAttribute(gDlgHwnd, DWORD(DWMWA_USE_IMMERSIVE_DARK_MODE),
                                 cast[LPCVOID](addr dark), DWORD(sizeof(BOOL)))
