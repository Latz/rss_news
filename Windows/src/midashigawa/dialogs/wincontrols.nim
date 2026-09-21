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

# -- Switches: an owner-drawn button (rounded track + knob), red when off and
# green when on, with its own label to the left. The on/off state lives in the
# button's GWLP_USERDATA; toggling and painting are done in handleThemeMsg.

const
  SwitchW = 44'i32
  SwitchH = 22'i32
  SwitchOn  = COLORREF(0x0043A02E)  # RGB 2E A0 43
  SwitchOff = COLORREF(0x002828C6)  # RGB C6 28 28
  SwitchOnDark  = COLORREF(0x002C681E)  # dimmed for dark mode: RGB 1E 68 2C
  SwitchOffDark = COLORREF(0x001A1A80)  # RGB 80 1A 1A

proc isSwitch(h: HWND): bool =
  h != 0 and (GetWindowLongW(h, GWL_STYLE) and 0xF) == BS_OWNERDRAW

proc getCheckBox*(hwnd: HWND, id: int): bool =
  ## Works for switches and for ordinary checkboxes.
  let h = GetDlgItem(hwnd, id.int32)
  if isSwitch(h): GetWindowLongPtrW(h, GWLP_USERDATA) != 0
  else: SendMessageW(h, BM_GETCHECK, 0, 0) == BST_CHECKED

proc setCheckBox*(hwnd: HWND, id: int, on: bool) =
  let h = GetDlgItem(hwnd, id.int32)
  if isSwitch(h):
    discard SetWindowLongPtrW(h, GWLP_USERDATA, if on: 1 else: 0)
    discard InvalidateRect(h, nil, FALSE)
  else:
    discard SendMessageW(h, BM_SETCHECK, if on: BST_CHECKED else: BST_UNCHECKED, 0)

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

proc makeSwitch*(parent: HWND, text: string, labelX, switchX, y, id: int32,
                 checked: bool): HWND =
  ## Label at labelX, the switch on the input-field axis switchX (row height 22).
  discard CreateWindowExW(DWORD(0), "STATIC", text,
    DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
    labelX, y + 3, switchX - labelX - 8, 20, parent, 0, GetModuleHandleW(nil), nil)
  result = CreateWindowExW(DWORD(0), "BUTTON", "",
    DWORD(WS_CHILD or WS_VISIBLE or BS_OWNERDRAW),
    switchX, y, SwitchW, SwitchH,
    parent, HMENU(id), GetModuleHandleW(nil), nil)
  discard SetWindowLongPtrW(result, GWLP_USERDATA, if checked: 1 else: 0)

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
  DarkText*  = COLORREF(0x00F0F0F0)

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
  elif gDark and cls[0] == WCHAR('S') and cls[3] == WCHAR('L') and cls[4] == WCHAR('i'):
    discard SetWindowTheme(child, "DarkMode_ItemsView", nil)   # SysListView32 (and its header)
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

proc drawSwitch(di: ptr DRAWITEMSTRUCT) =
  let on = GetWindowLongPtrW(di.hwndItem, GWLP_USERDATA) != 0
  let enabled = (di.itemState and ODS_DISABLED) == 0
  let rc = di.rcItem
  let w = rc.right - rc.left
  let h = rc.bottom - rc.top
  discard FillRect(di.hDC, unsafeAddr di.rcItem, if gDark: gDarkBrush else: GetSysColorBrush(COLOR_BTNFACE))
  var track = if gDark: (if on: SwitchOnDark else: SwitchOffDark)
              else:     (if on: SwitchOn else: SwitchOff)
  if not enabled:   # washed out
    let r = (track.int and 0xFF); let g = (track.int shr 8) and 0xFF; let b = (track.int shr 16) and 0xFF
    track = COLORREF(((b + 255) div 2 shl 16) or ((g + 255) div 2 shl 8) or ((r + 255) div 2))
  let brTrack = CreateSolidBrush(track)
  let brKnob  = CreateSolidBrush(if gDark: COLORREF(0x00000000) else: COLORREF(0x00FFFFFF))  # black knob in dark mode
  let oldBr   = SelectObject(di.hDC, cast[HGDIOBJ](brTrack))
  let oldPen  = SelectObject(di.hDC, GetStockObject(NULL_PEN))
  discard RoundRect(di.hDC, rc.left, rc.top, rc.right + 1, rc.bottom + 1, h, h)
  discard SelectObject(di.hDC, cast[HGDIOBJ](brKnob))
  let d = h - 6                                   # knob diameter, 3 px margin
  let kx = if on: rc.left + w - 3 - d else: rc.left + 3
  discard Ellipse(di.hDC, kx, rc.top + 3, kx + d + 1, rc.top + 3 + d + 1)
  discard SelectObject(di.hDC, oldBr)
  discard SelectObject(di.hDC, oldPen)
  discard DeleteObject(cast[HGDIOBJ](brTrack))
  discard DeleteObject(cast[HGDIOBJ](brKnob))
  if (di.itemState and ODS_FOCUS) != 0:
    var f = rc
    InflateRect(addr f, 1, 1)
    discard DrawFocusRect(di.hDC, addr f)

proc handleThemeMsg*(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                     res: var LRESULT): bool =
  ## Shared by the settings and debug window procs: paints the window and its
  ## controls dark while Windows is in dark app mode, and re-themes live when
  ## the setting changes. Returns true if the message was handled (`res` set).
  case msg
  of WM_DRAWITEM:
    let di = cast[ptr DRAWITEMSTRUCT](lParam)
    if di.CtlType == ODT_BUTTON and isSwitch(di.hwndItem):
      drawSwitch(di)
      res = 1
      return true
    return false
  of WM_COMMAND:
    # a click on a switch flips it; the parent's own handler still runs afterwards
    if HIWORD(wParam) == BN_CLICKED and isSwitch(HWND(lParam)):
      let h = HWND(lParam)
      discard SetWindowLongPtrW(h, GWLP_USERDATA, if GetWindowLongPtrW(h, GWLP_USERDATA) != 0: 0 else: 1)
      discard InvalidateRect(h, nil, FALSE)
    return false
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

proc darkListColors*(list: HWND) =
  ## List views ignore WM_CTLCOLOR*: in dark mode set their colours directly.
  if not gDark: return
  discard SendMessageW(list, 0x1001, 0, LPARAM(DarkEditBg))   # LVM_SETBKCOLOR
  discard SendMessageW(list, 0x1026, 0, LPARAM(DarkEditBg))   # LVM_SETTEXTBKCOLOR
  discard SendMessageW(list, 0x1024, 0, LPARAM(DarkText))     # LVM_SETTEXTCOLOR
  let header = HWND(SendMessageW(list, 0x101F, 0, 0))         # LVM_GETHEADER
  if header != 0: discard SetWindowTheme(header, "DarkMode_ItemsView", nil)

proc addTabStops*(child: HWND, lp: LPARAM): WINBOOL {.stdcall.} =
  ## EnumChildWindows callback: edits and buttons (not group boxes) become Tab stops.
  var cls: array[8, WCHAR]
  discard GetClassNameW(child, cast[LPWSTR](addr cls[0]), 8)
  let isButton = cls[0] == WCHAR('B')
  let isEdit   = cls[0] == WCHAR('E')
  if isEdit or (isButton and (GetWindowLongW(child, GWL_STYLE) and 0xF) != BS_GROUPBOX):
    discard SetWindowLongW(child, GWL_STYLE, GetWindowLongW(child, GWL_STYLE) or WS_TABSTOP)
  1

proc runModal*(owner, dlg: HWND) =
  ## Blocks in its own message loop until `dlg` is destroyed; `owner` is
  ## disabled meanwhile. Tab/Enter/Esc work through IsDialogMessage.
  discard EnableWindow(owner, FALSE)
  var msg: MSG
  while IsWindow(dlg) != 0:
    let r = GetMessageW(addr msg, 0, 0, 0)
    if r == 0:                       # WM_QUIT: pass it on to the main loop
      PostQuitMessage(int32(msg.wParam))
      break
    if r < 0: break
    if IsDialogMessageW(dlg, addr msg) == 0:
      TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
  discard EnableWindow(owner, TRUE)
  discard SetForegroundWindow(owner)

proc darkThemeActive*(): bool = gDark

var gRegisteredClasses: seq[string]

proc registerDialogClass*(name: string, wndProc: WNDPROC) =
  ## Registers a plain dialog-style window class once (button-face background,
  ## arrow cursor); later calls with the same name do nothing.
  if name in gRegisteredClasses: return
  gRegisteredClasses.add(name)
  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = wndProc
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
  let wsClass      = +$name
  wc.lpszClassName = wsClass
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)
