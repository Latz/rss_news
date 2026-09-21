## Small Win32 dialog-control helpers shared by settingsdialog.nim and
## debugdialog.nim: reading control values back and creating simple
## label/edit/checkbox/button children in a WM_CREATE handler.

import std/strutils
import winim/lean

proc getEditText*(hwnd: HWND, id: int): string =
  let h = GetDlgItem(hwnd, id.int32)
  let len = GetWindowTextLengthW(h) + 1
  var buf = newSeq[WCHAR](len)
  discard GetWindowTextW(h, cast[LPWSTR](addr buf[0]), len.int32)
  result = ""
  for w in buf:
    if w == 0: break
    result.add(char(w.int and 0xFF))  # ASCII range only for these fields

proc getEditTextW*(hwnd: HWND, id: int): string =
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

proc getCheckBox*(hwnd: HWND, id: int): bool =
  SendDlgItemMessageW(hwnd, id.int32, BM_GETCHECK, 0, 0) == BST_CHECKED

proc getSpinInt*(hwnd: HWND, id: int): int =
  try: parseInt(getEditText(hwnd, id))
  except: 0

proc makeLabel*(parent: HWND, text: string, x, y, w, h: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", text,
    DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
    x, y, w, h, parent, 0, GetModuleHandleW(nil), nil)

proc makeEdit*(parent: HWND, text: string, x, y, w, h, id: int32,
              multiline = false): HWND =
  let multiStyle = if multiline: ES_MULTILINE or ES_WANTRETURN or WS_VSCROLL or ES_AUTOVSCROLL else: 0
  let style = DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or ES_AUTOHSCROLL or multiStyle)
  result = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", text,
    style, x, y, w, h, parent, HMENU(id),
    GetModuleHandleW(nil), nil)

proc makeCheck*(parent: HWND, text: string, x, y, w, h, id: int32,
               checked: bool): HWND =
  let hw = CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_AUTOCHECKBOX),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)
  discard SendMessageW(hw, BM_SETCHECK, if checked: BST_CHECKED else: BST_UNCHECKED, 0)
  hw

proc makeButton*(parent: HWND, text: string, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

var gUiFont: HFONT

# ── Dark mode (follows the Windows "app mode" setting) ───────────────────────

proc DwmSetWindowAttribute(hwnd: HWND, attr: DWORD, pv: pointer, cb: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc SetWindowTheme(hwnd: HWND, subApp, subIdList: LPCWSTR): HRESULT
  {.stdcall, dynlib: "uxtheme.dll", importc.}

const
  DarkBg     = COLORREF(0x00202020)  # window background
  DarkEditBg = COLORREF(0x002B2B2B)  # edit controls
  DarkText   = COLORREF(0x00F0F0F0)

var
  gDark: bool
  gDarkBrush, gDarkEditBrush: HBRUSH
  gForceDark = -1  # theme preset: -1 follow Windows, 0 light, 1 dark

proc systemUsesDark*(): bool =
  ## Windows Settings > Personalization > Colors > "Choose your default app mode".
  var v, size: DWORD = 4
  result = RegGetValueW(HKEY_CURRENT_USER,
    r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
    "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr v, addr size) == 0 and v == 0

proc setDialogTheme*(force: int) =
  ## Theme preset for every dialog: -1 = follow the Windows app mode, 0 = light, 1 = dark.
  gForceDark = force

proc dialogThemeForce*(): int = gForceDark

proc themeIsDark(): bool =
  if gForceDark >= 0: gForceDark == 1 else: systemUsesDark()

proc setChildTheme(child: HWND, lp: LPARAM): WINBOOL {.stdcall.} =
  var cls: array[8, WCHAR]
  discard GetClassNameW(child, cast[LPWSTR](addr cls[0]), 8)
  let btnType = GetWindowLongW(child, GWL_STYLE) and 0xF
  if gDark and cls[0] == WCHAR('B') and (btnType == BS_CHECKBOX or btnType == BS_AUTOCHECKBOX or
                                          btnType == BS_GROUPBOX):
    # A themed checkbox draws its label in the theme's (black) text color and
    # ignores WM_CTLCOLOR*; the un-themed classic one honours it.
    discard SetWindowTheme(child, "", "")
  elif gDark and cls[0] == WCHAR('C') and cls[1] == WCHAR('o') and cls[2] == WCHAR('m'):
    discard SetWindowTheme(child, "DarkMode_CFD", nil)   # ComboBox
  else:
    discard SetWindowTheme(child, (if gDark: "DarkMode_Explorer" else: "Explorer"), nil)
  1

proc applyTheme(hwnd: HWND) =
  var on: DWORD = if gDark: 1 else: 0
  # attribute 20 (Win10 20H1+/Win11); 19 on the earlier 1903/1909 builds
  if DwmSetWindowAttribute(hwnd, 20, addr on, 4) != 0:
    discard DwmSetWindowAttribute(hwnd, 19, addr on, 4)
  discard EnumChildWindows(hwnd, setChildTheme, 0)
  discard RedrawWindow(hwnd, nil, 0, RDW_INVALIDATE or RDW_ERASE or RDW_ALLCHILDREN or RDW_FRAME)

proc handleThemeMsg*(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                     res: var LRESULT): bool =
  ## Shared by the settings and debug window procs: paints the window and its
  ## controls dark while Windows is in dark app mode, and re-themes live when
  ## the setting changes. Returns true if the message was handled (`res` set).
  case msg
  of WM_ERASEBKGND:
    if not gDark: return false
    var rc: RECT
    discard GetClientRect(hwnd, addr rc)
    discard FillRect(HDC(wParam), addr rc, gDarkBrush)
    res = 1
    return true
  of WM_CTLCOLORSTATIC, WM_CTLCOLOREDIT, WM_CTLCOLORBTN, WM_CTLCOLORLISTBOX, WM_CTLCOLORDLG:
    if not gDark: return false
    var cls: array[8, WCHAR]
    discard GetClassNameW(HWND(lParam), cast[LPWSTR](addr cls[0]), 8)
    # "Edit" (incl. read-only) and list boxes get the lighter field color
    let isEdit = (cls[0] == WCHAR('E') and cls[1] == WCHAR('d')) or msg == WM_CTLCOLORLISTBOX
    let hdc = HDC(wParam)
    discard SetTextColor(hdc, DarkText)
    discard SetBkColor(hdc, if isEdit: DarkEditBg else: DarkBg)
    res = cast[LRESULT](if isEdit: gDarkEditBrush else: gDarkBrush)
    return true
  of WM_SETTINGCHANGE:
    let now = themeIsDark()
    if now != gDark:
      gDark = now
      applyTheme(hwnd)
    return false
  else:
    return false


proc darkDialogHook*(hdlg: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): UINT_PTR {.stdcall.} =
  ## CF_ENABLEHOOK / OFN_ENABLEHOOK procedure for common dialogs (e.g. the font
  ## chooser): themes the dialog dark while Windows is in dark app mode.
  ## Returning 0 leaves the message to the dialog's own processing.
  if msg == WM_INITDIALOG:
    gDark = themeIsDark()
    if gDark:
      if gDarkBrush == 0:
        gDarkBrush     = CreateSolidBrush(DarkBg)
        gDarkEditBrush = CreateSolidBrush(DarkEditBg)
      applyTheme(hdlg)
    return 0
  if msg == WM_DRAWITEM and gDark:
    # The font chooser's owner-drawn lists paint with COLOR_WINDOW (white), so
    # draw those items ourselves (the TrueType marker icon is dropped).
    let di = cast[ptr DRAWITEMSTRUCT](lParam)
    if (di.CtlType == ODT_COMBOBOX or di.CtlType == ODT_LISTBOX) and di.itemID != UINT(-1):
      var buf: array[128, WCHAR]
      discard SendMessageW(di.hwndItem,
        if di.CtlType == ODT_COMBOBOX: CB_GETLBTEXT else: LB_GETTEXT,
        WPARAM(di.itemID), cast[LPARAM](addr buf[0]))
      let sel = (di.itemState and ODS_SELECTED) != 0
      discard FillRect(di.hDC, addr di.rcItem,
        if sel: GetSysColorBrush(COLOR_HIGHLIGHT) else: gDarkEditBrush)
      discard SetBkMode(di.hDC, TRANSPARENT)
      discard SetTextColor(di.hDC, if sel: GetSysColor(COLOR_HIGHLIGHTTEXT) else: DarkText)
      var rc = di.rcItem
      rc.left += 6
      discard DrawTextW(di.hDC, cast[LPWSTR](addr buf[0]), -1, addr rc,
                        DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX)
      return 1
  var res: LRESULT
  if handleThemeMsg(hdlg, msg, wParam, lParam, res): return UINT_PTR(res)
  0

proc setChildFont(child: HWND, font: LPARAM): WINBOOL {.stdcall.} =
  discard SendMessageW(child, WM_SETFONT, WPARAM(font), 1)
  1

proc applyModernStyle*(hwndParent: HWND) =
  ## Gives every child control Segoe UI instead of the default bitmap system
  ## font. Call once after the controls exist. (Common Controls v6 visual
  ## styles come from the manifest winim64.res already links in.)
  if gUiFont == 0:
    gUiFont = CreateFontW(-12, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
      OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
      DEFAULT_PITCH or FF_DONTCARE, "Segoe UI")
  discard EnumChildWindows(hwndParent, setChildFont, LPARAM(gUiFont))
  if gDarkBrush == 0:
    gDarkBrush     = CreateSolidBrush(DarkBg)
    gDarkEditBrush = CreateSolidBrush(DarkEditBg)
  gDark = themeIsDark()
  applyTheme(hwndParent)

proc retheme*(hwnd: HWND) =
  ## Re-applies the current theme preset to an already open window.
  gDark = themeIsDark()
  if gDarkBrush == 0:
    gDarkBrush     = CreateSolidBrush(DarkBg)
    gDarkEditBrush = CreateSolidBrush(DarkEditBg)
  applyTheme(hwnd)
