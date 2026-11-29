## Small Win32 dialog-control helpers shared by settingsdialog.nim and
## debugdialog.nim: reading control values back and creating simple
## label/edit/checkbox/button children in a WM_CREATE handler.

import std/strutils
import std/tables
import winim/lean
import winim/inc/commdlg

proc getEditText*(hwnd: HWND, id: int): string =
  ## Text of an edit control, ASCII only (each character is cut to its low byte) -
  ## fine for the numeric fields; use getEditTextW for free text.
  let editCtrl = GetDlgItem(hwnd, id.int32)
  let bufLen = GetWindowTextLengthW(editCtrl) + 1
  var buffer = newSeq[WCHAR](bufLen)
  discard GetWindowTextW(editCtrl, cast[LPWSTR](addr buffer[0]), bufLen.int32)
  result = ""
  for wch in buffer:
    if wch == 0: break
    result.add(char(wch.int and 0xFF))  # ASCII range only for these fields

proc getEditTextW*(hwnd: HWND, id: int): string =
  ## Text of an edit control as a UTF-8 string (handles non-ASCII input).
  let editCtrl = GetDlgItem(hwnd, id.int32)
  let bufLen = GetWindowTextLengthW(editCtrl) + 1
  var buffer = newSeq[WCHAR](bufLen + 1)
  discard GetWindowTextW(editCtrl, cast[LPWSTR](addr buffer[0]), (bufLen + 1).int32)
  # Convert WCHAR array to UTF-8 Nim string
  var utf8: string = ""
  var idx = 0
  while idx < buffer.len and buffer[idx] != 0:
    let codeUnit = buffer[idx].int
    if codeUnit < 0x80:
      utf8.add(char(codeUnit))
    elif codeUnit < 0x800:
      utf8.add(char(0xC0 or (codeUnit shr 6)))
      utf8.add(char(0x80 or (codeUnit and 0x3F)))
    else:
      utf8.add(char(0xE0 or (codeUnit shr 12)))
      utf8.add(char(0x80 or ((codeUnit shr 6) and 0x3F)))
      utf8.add(char(0x80 or (codeUnit and 0x3F)))
    inc idx
  result = utf8

# -- Switches: an owner-drawn button (rounded track + knob), red when off and
# green when on, with its own label to the left. The on/off state lives in the
# button's GWLP_USERDATA; toggling and painting are done in handleThemeMsg.

const
  SwitchW = 44'i32   # switch size in px
  SwitchH = 22'i32
  SwitchOn  = COLORREF(0x0043A02E)  # RGB 2E A0 43
  SwitchOff = COLORREF(0x002828C6)  # RGB C6 28 28
  SwitchOnDark  = COLORREF(0x002C681E)  # dimmed for dark mode: RGB 1E 68 2C
  SwitchOffDark = COLORREF(0x001A1A80)  # RGB 80 1A 1A

# -- Toggle animation: a switch slides/crossfades from its old to its new
# state over a few ticks instead of snapping. GWLP_USERDATA stays the
# authoritative logical (target) state throughout, so getCheckBox/setCheckBox
# always reflect it instantly; gSwitchAnims only tracks the visual progress.

const
  SwitchAnimStepMs  = 15'i32              # timer tick interval
  SwitchAnimTotalMs = 165'i32             # total animation duration
  SwitchAnimSteps   = SwitchAnimTotalMs div SwitchAnimStepMs   # ticks per animation (11)

type
  SwitchAnimState = object
    fromProgress: float   # visual progress (0.0=off..1.0=on) when the click landed
    toProgress: float     # target progress, mirrors GWLP_USERDATA
    step: int32           # ticks elapsed so far

var gSwitchAnims = initTable[HWND, SwitchAnimState]()   # running animations, by switch handle

proc easeOutCubic(progress: float): float =
  ## Easing for the knob: fast start, slow finish (t and result in 0..1).
  let inv = 1.0 - progress
  1.0 - inv * inv * inv

proc switchProgress(ctrl: HWND): float =
  ## Visual progress for drawing: interpolated while animating, else the
  ## instant logical state from GWLP_USERDATA.
  if gSwitchAnims.hasKey(ctrl):
    let anim = gSwitchAnims[ctrl]
    let progress = easeOutCubic(min(1.0, anim.step.float / SwitchAnimSteps.float))
    anim.fromProgress + (anim.toProgress - anim.fromProgress) * progress
  else:
    (if GetWindowLongPtrW(ctrl, GWLP_USERDATA) != 0: 1.0 else: 0.0)

proc isSwitch(ctrl: HWND): bool =
  ## Switches are the owner-drawn buttons (see makeSwitch).
  ctrl != 0 and (GetWindowLongW(ctrl, GWL_STYLE) and 0xF) == BS_OWNERDRAW

proc getCheckBox*(hwnd: HWND, id: int): bool =
  ## Works for switches and for ordinary checkboxes.
  let ctrl = GetDlgItem(hwnd, id.int32)
  if isSwitch(ctrl): GetWindowLongPtrW(ctrl, GWLP_USERDATA) != 0
  else: SendMessageW(ctrl, BM_GETCHECK, 0, 0) == BST_CHECKED

proc setCheckBox*(hwnd: HWND, id: int, checked: bool) =
  ## Sets a switch or ordinary checkbox without animation.
  let ctrl = GetDlgItem(hwnd, id.int32)
  if isSwitch(ctrl):
    discard SetWindowLongPtrW(ctrl, GWLP_USERDATA, if checked: 1 else: 0)
    # programmatic set: snap instantly, cancel any in-flight animation
    gSwitchAnims.del(ctrl)
    discard KillTimer(hwnd, UINT_PTR(ctrl))
    discard InvalidateRect(ctrl, nil, FALSE)
  else:
    discard SendMessageW(ctrl, BM_SETCHECK, if checked: BST_CHECKED else: BST_UNCHECKED, 0)

proc getSpinInt*(hwnd: HWND, id: int): int =
  ## Integer typed into an edit control; 0 when empty or not a number.
  try: parseInt(getEditText(hwnd, id))
  except: 0

proc makeLabel*(parent: HWND, text: string, x, y, w, h: int32) =
  ## Left-aligned static text.
  discard CreateWindowExW(DWORD(0), "STATIC", text,
    DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
    x, y, w, h, parent, 0, GetModuleHandleW(nil), nil)

proc makeEdit*(parent: HWND, text: string, x, y, w, h, id: int32,
              multiline = false): HWND =
  ## Single-line edit with a sunken border; `multiline` adds Enter handling and a vertical scrollbar.
  let multiStyle = if multiline: ES_MULTILINE or ES_WANTRETURN or WS_VSCROLL or ES_AUTOVSCROLL else: 0
  let style = DWORD(WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL or multiStyle)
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
  ## Push button; clicks arrive at the parent as WM_COMMAND with `id`.
  # WS_CLIPSIBLINGS: without it, an overlapping sibling repainting itself
  # (e.g. a background panel) isn't clipped against this button's rect and
  # can paint straight over it, regardless of Z-order (see feedmanager.nim's
  # toolbar panel).
  discard CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or WS_CLIPSIBLINGS or BS_PUSHBUTTON),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)

var gUiFont: HFONT   # shared Segoe UI font for all dialog controls, created on first use

# ── Dark mode (follows the Windows "app mode" setting) ───────────────────────

# dwmapi: switches the title bar between light and dark
proc DwmSetWindowAttribute(hwnd: HWND, attr: DWORD, value: pointer, size: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
# uxtheme: picks the visual style of a control (e.g. the dark variants)
proc SetWindowTheme(hwnd: HWND, subApp, subIdList: LPCWSTR): HRESULT
  {.stdcall, dynlib: "uxtheme.dll", importc.}

const
  DarkBg     = COLORREF(0x00202020)  # window background
  DarkEditBg = COLORREF(0x002B2B2B)  # edit controls
  DarkText*  = COLORREF(0x00F0F0F0)  # text in dark mode

var
  gDark: bool                        # dark mode is currently applied
  gDarkBrush, gDarkEditBrush: HBRUSH # brushes for DarkBg / DarkEditBg, created on first use
  gForceDark = -1  # theme preset: -1 follow Windows, 0 light, 1 dark

proc systemUsesDark*(): bool =
  ## Windows Settings > Personalization > Colors > "Choose your default app mode".
  var value, size: DWORD = 4
  result = RegGetValueW(HKEY_CURRENT_USER,
    r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
    "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr value, addr size) == 0 and value == 0

proc setDialogTheme*(force: int) =
  ## Theme preset for every dialog: -1 = follow the Windows app mode, 0 = light, 1 = dark.
  gForceDark = force

proc dialogThemeForce*(): int =
  ## The current setDialogTheme value (-1 / 0 / 1).
  gForceDark

proc themeIsDark(): bool =
  ## Whether dialogs should be dark now: the forced preset, else the Windows app mode.
  if gForceDark >= 0: gForceDark == 1 else: systemUsesDark()

proc setChildTheme(child: HWND, lParam: LPARAM): WINBOOL {.stdcall.} =
  ## EnumChildWindows callback: gives each control the visual style that fits its
  ## class (identified by the first letters of the class name) and the current mode.
  discard lParam
  var className: array[8, WCHAR]
  discard GetClassNameW(child, cast[LPWSTR](addr className[0]), 8)
  let btnType = GetWindowLongW(child, GWL_STYLE) and 0xF
  if gDark and className[0] == WCHAR('B') and (btnType == BS_CHECKBOX or btnType == BS_AUTOCHECKBOX or
                                          btnType == BS_GROUPBOX):
    # A themed checkbox draws its label in the theme's (black) text color and
    # ignores WM_CTLCOLOR*; the un-themed classic one honours it.
    discard SetWindowTheme(child, "", "")
  elif gDark and className[0] == WCHAR('C') and className[1] == WCHAR('o') and className[2] == WCHAR('m'):
    discard SetWindowTheme(child, "DarkMode_CFD", nil)   # ComboBox
  elif gDark and className[0] == WCHAR('S') and className[3] == WCHAR('L') and className[4] == WCHAR('i'):
    discard SetWindowTheme(child, "DarkMode_ItemsView", nil)   # SysListView32 (and its header)
  else:
    discard SetWindowTheme(child, (if gDark: "DarkMode_Explorer" else: "Explorer"), nil)
  1

proc applyTheme(hwnd: HWND) =
  ## Applies gDark to a window: title bar, all child controls, then a full repaint.
  var darkMode: DWORD = if gDark: 1 else: 0
  # attribute 20 (Win10 20H1+/Win11); 19 on the earlier 1903/1909 builds
  if DwmSetWindowAttribute(hwnd, 20, addr darkMode, 4) != 0:
    discard DwmSetWindowAttribute(hwnd, 19, addr darkMode, 4)
  discard EnumChildWindows(hwnd, setChildTheme, 0)
  discard RedrawWindow(hwnd, nil, 0, RDW_INVALIDATE or RDW_ERASE or RDW_ALLCHILDREN or RDW_FRAME)

const SwitchSuperSample = 4'i32  # supersample factor for the offscreen render (fake AA via HALFTONE downscale)

proc lerpColor(fromColor, toColor: COLORREF, progress: float): COLORREF =
  ## Per-channel blend of two colours; t = 0 gives fromColor, t = 1 gives toColor.
  let fromRgb = fromColor.int; let toRgb = toColor.int
  template lerpByte(shift: int): int =
    let fromChannel = (fromRgb shr shift) and 0xFF
    let toChannel = (toRgb shr shift) and 0xFF
    int(fromChannel.float + (toChannel.float - fromChannel.float) * progress)
  COLORREF(lerpByte(0) or (lerpByte(8) shl 8) or (lerpByte(16) shl 16))

proc drawSwitch(drawItem: ptr DRAWITEMSTRUCT) =
  ## WM_DRAWITEM handler for a switch: rounded track (colour blends red -> green with
  ## the progress), round knob (slides with the progress), focus rectangle.
  let progress = switchProgress(drawItem.hwndItem)   # 0.0=off .. 1.0=on, incl. mid-animation
  let enabled = (drawItem.itemState and ODS_DISABLED) == 0
  # background first, so the rounded corners blend into the dialog
  let itemRect = drawItem.rcItem
  let width = itemRect.right - itemRect.left
  let height = itemRect.bottom - itemRect.top
  discard FillRect(drawItem.hDC, unsafeAddr drawItem.rcItem, if gDark: gDarkBrush else: GetSysColorBrush(COLOR_BTNFACE))

  # track colour follows the animation; a disabled switch is mixed towards white
  var track = lerpColor(if gDark: SwitchOffDark else: SwitchOff,
                         if gDark: SwitchOnDark else: SwitchOn, progress)
  if not enabled:   # washed out
    let red = (track.int and 0xFF); let green = (track.int shr 8) and 0xFF; let blue = (track.int shr 16) and 0xFF
    track = COLORREF(((blue + 255) div 2 shl 16) or ((green + 255) div 2 shl 8) or ((red + 255) div 2))

  # Render the pill + knob at N x scale into an offscreen bitmap, then
  # StretchBlt it down with HALFTONE: cheap area-averaged AA without GDI+.
  let bigW = width * SwitchSuperSample
  let bigH = height * SwitchSuperSample
  let memDC = CreateCompatibleDC(drawItem.hDC)
  let memBmp = CreateCompatibleBitmap(drawItem.hDC, bigW, bigH)
  let oldBmp = SelectObject(memDC, cast[HGDIOBJ](memBmp))

  var bigRect = RECT(left: 0, top: 0, right: bigW, bottom: bigH)
  discard FillRect(memDC, addr bigRect, if gDark: gDarkBrush else: GetSysColorBrush(COLOR_BTNFACE))

  let brTrack = CreateSolidBrush(track)
  let brKnob  = CreateSolidBrush(if gDark: COLORREF(0x00000000) else: COLORREF(0x00FFFFFF))  # black knob in dark mode
  let oldBrush = SelectObject(memDC, cast[HGDIOBJ](brTrack))
  let oldPen  = SelectObject(memDC, GetStockObject(NULL_PEN))
  discard RoundRect(memDC, 0, 0, bigW + SwitchSuperSample, bigH + SwitchSuperSample, bigH, bigH)
  discard SelectObject(memDC, cast[HGDIOBJ](brKnob))
  let knobDiameter = (height - 6) * SwitchSuperSample             # knob diameter, 3 px margin
  let knobMargin = 3 * SwitchSuperSample
  let knobTravel = bigW - 2 * knobMargin - knobDiameter
  let knobX = knobMargin + int32(knobTravel.float * progress)
  discard Ellipse(memDC, knobX, knobMargin, knobX + knobDiameter + SwitchSuperSample,
                   knobMargin + knobDiameter + SwitchSuperSample)
  # restore/free the GDI objects
  discard SelectObject(memDC, oldBrush)
  discard SelectObject(memDC, oldPen)
  discard DeleteObject(cast[HGDIOBJ](brTrack))
  discard DeleteObject(cast[HGDIOBJ](brKnob))

  # HALFTONE needs SetBrushOrgEx (per MSDN) so the dither pattern doesn't shift.
  discard SetStretchBltMode(drawItem.hDC, HALFTONE)
  discard SetBrushOrgEx(drawItem.hDC, 0, 0, nil)
  discard StretchBlt(drawItem.hDC, itemRect.left, itemRect.top, width, height,
                      memDC, 0, 0, bigW, bigH, SRCCOPY)

  discard SelectObject(memDC, oldBmp)
  discard DeleteObject(cast[HGDIOBJ](memBmp))
  discard DeleteDC(memDC)

  # keyboard focus ring just outside the switch
  if (drawItem.itemState and ODS_FOCUS) != 0:
    var focusRect = itemRect
    InflateRect(addr focusRect, 1, 1)
    discard DrawFocusRect(drawItem.hDC, addr focusRect)

proc handleThemeMsg*(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                     res: var LRESULT): bool =
  ## Shared by the settings and debug window procs: paints the window and its
  ## controls dark while Windows is in dark app mode, and re-themes live when
  ## the setting changes. Returns true if the message was handled (`res` set).
  case msg
  of WM_DRAWITEM:   # owner-drawn switches
    let drawItem = cast[ptr DRAWITEMSTRUCT](lParam)
    if drawItem.CtlType == ODT_BUTTON and isSwitch(drawItem.hwndItem):
      drawSwitch(drawItem)
      res = 1
      return true
    return false
  of WM_COMMAND:   # switch clicks
    # a click on a switch flips it; the parent's own handler still runs afterwards
    if HIWORD(wParam) == BN_CLICKED and isSwitch(HWND(lParam)):
      let switchCtrl = HWND(lParam)
      let nowOn = GetWindowLongPtrW(switchCtrl, GWLP_USERDATA) == 0
      # animate from wherever it visually is now (so a click mid-animation
      # reverses smoothly instead of jumping) -- must read this BEFORE flipping
      # GWLP_USERDATA, since the non-animating fallback in switchProgress reads it
      let fromProgress = switchProgress(switchCtrl)
      discard SetWindowLongPtrW(switchCtrl, GWLP_USERDATA, if nowOn: 1 else: 0)
      gSwitchAnims[switchCtrl] = SwitchAnimState(
        fromProgress: fromProgress,
        toProgress: (if nowOn: 1.0 else: 0.0),
        step: 0)
      discard SetTimer(hwnd, UINT_PTR(switchCtrl), UINT(SwitchAnimStepMs), nil)
      discard InvalidateRect(switchCtrl, nil, FALSE)
    return false
  of WM_TIMER:   # animation tick of a switch
    let switchCtrl = HWND(wParam)   # timer ID is the switch's own HWND
    if not gSwitchAnims.hasKey(switchCtrl):
      return false                  # not ours: let other timers (e.g. TIMER_REFRESH) through
    var anim = gSwitchAnims[switchCtrl]
    inc anim.step
    if anim.step >= SwitchAnimSteps:
      gSwitchAnims.del(switchCtrl)
      discard KillTimer(hwnd, UINT_PTR(switchCtrl))
    else:
      gSwitchAnims[switchCtrl] = anim
    discard InvalidateRect(switchCtrl, nil, FALSE)
    res = 0
    return true
  of WM_DESTROY:   # stop the animations of this window's switches
    var toRemove: seq[HWND]
    for ctrl in gSwitchAnims.keys:
      if IsChild(hwnd, ctrl) != 0: toRemove.add(ctrl)
    for ctrl in toRemove:
      discard KillTimer(hwnd, UINT_PTR(ctrl))
      gSwitchAnims.del(ctrl)
    return false
  of WM_ERASEBKGND:   # dark window background
    if not gDark: return false
    var clientRect: RECT
    discard GetClientRect(hwnd, addr clientRect)
    discard FillRect(HDC(wParam), addr clientRect, gDarkBrush)
    res = 1
    return true
  of WM_CTLCOLORSTATIC, WM_CTLCOLOREDIT, WM_CTLCOLORBTN, WM_CTLCOLORLISTBOX, WM_CTLCOLORDLG:
    # control colours in dark mode: light text, dark background (the returned brush)
    if not gDark: return false
    var className: array[8, WCHAR]
    discard GetClassNameW(HWND(lParam), cast[LPWSTR](addr className[0]), 8)
    # "Edit" (incl. read-only) and list boxes get the lighter field color
    let isEdit = (className[0] == WCHAR('E') and className[1] == WCHAR('d')) or msg == WM_CTLCOLORLISTBOX
    let hdc = HDC(wParam)
    discard SetTextColor(hdc, DarkText)
    discard SetBkColor(hdc, if isEdit: DarkEditBg else: DarkBg)
    res = cast[LRESULT](if isEdit: gDarkEditBrush else: gDarkBrush)
    return true
  of WM_SETTINGCHANGE:   # Windows switched light/dark: re-theme if we follow it
    let nowDark = themeIsDark()
    if nowDark != gDark:
      gDark = nowDark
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
    let drawItem = cast[ptr DRAWITEMSTRUCT](lParam)
    if (drawItem.CtlType == ODT_COMBOBOX or drawItem.CtlType == ODT_LISTBOX) and drawItem.itemID != UINT(-1):
      var itemText: array[128, WCHAR]
      discard SendMessageW(drawItem.hwndItem,
        if drawItem.CtlType == ODT_COMBOBOX: CB_GETLBTEXT else: LB_GETTEXT,
        WPARAM(drawItem.itemID), cast[LPARAM](addr itemText[0]))
      let isSelected = (drawItem.itemState and ODS_SELECTED) != 0
      discard FillRect(drawItem.hDC, addr drawItem.rcItem,
        if isSelected: GetSysColorBrush(COLOR_HIGHLIGHT) else: gDarkEditBrush)
      discard SetBkMode(drawItem.hDC, TRANSPARENT)
      discard SetTextColor(drawItem.hDC, if isSelected: GetSysColor(COLOR_HIGHLIGHTTEXT) else: DarkText)
      var itemRect = drawItem.rcItem
      itemRect.left += 6
      discard DrawTextW(drawItem.hDC, cast[LPWSTR](addr itemText[0]), -1, addr itemRect,
                        DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX)
      return 1
  var msgResult: LRESULT
  if handleThemeMsg(hdlg, msg, wParam, lParam, msgResult): return UINT_PTR(msgResult)
  0

proc setChildFont(child: HWND, font: LPARAM): WINBOOL {.stdcall.} =
  ## EnumChildWindows callback: sets the font of one control.
  discard SendMessageW(child, WM_SETFONT, WPARAM(font), 1)
  1

proc applyModernStyle*(hwndParent: HWND) =
  ## Gives every child control Segoe UI instead of the default bitmap system
  ## font. Call once after the controls exist. (Common Controls v6 visual
  ## styles come from the manifest winim64.res already links in.)
  if gUiFont == 0:   # -12 = 12px character height, roughly 9pt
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

proc addTabStops*(child: HWND, lParam: LPARAM): WINBOOL {.stdcall.} =
  ## EnumChildWindows callback: edits and buttons (not group boxes) become Tab stops.
  discard lParam
  var className: array[8, WCHAR]
  discard GetClassNameW(child, cast[LPWSTR](addr className[0]), 8)
  let isButton = className[0] == WCHAR('B')
  let isEdit   = className[0] == WCHAR('E')
  if isEdit or (isButton and (GetWindowLongW(child, GWL_STYLE) and 0xF) != BS_GROUPBOX):
    discard SetWindowLongW(child, GWL_STYLE, GetWindowLongW(child, GWL_STYLE) or WS_TABSTOP)
  1

proc runModal*(owner, dlg: HWND) =
  ## Blocks in its own message loop until `dlg` is destroyed; `owner` is
  ## disabled meanwhile. Tab/Enter/Esc work through IsDialogMessage.
  discard EnableWindow(owner, FALSE)
  var msg: MSG
  while IsWindow(dlg) != 0:
    let getMsgResult = GetMessageW(addr msg, 0, 0, 0)
    if getMsgResult == 0:                       # WM_QUIT: pass it on to the main loop
      PostQuitMessage(int32(msg.wParam))
      break
    if getMsgResult < 0: break
    if IsDialogMessageW(dlg, addr msg) == 0:
      TranslateMessage(addr msg)
      discard DispatchMessageW(addr msg)
  discard EnableWindow(owner, TRUE)
  discard SetForegroundWindow(owner)

proc darkThemeActive*(): bool =
  ## Whether the dialogs are currently dark.
  gDark

var gRegisteredClasses: seq[string]   # class names already registered

proc registerDialogClass*(name: string, wndProc: WNDPROC) =
  ## Registers a plain dialog-style window class once (button-face background,
  ## arrow cursor); later calls with the same name do nothing.
  if name in gRegisteredClasses: return
  gRegisteredClasses.add(name)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize        = UINT(sizeof(WNDCLASSEXW))
  windowClass.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  windowClass.lpfnWndProc   = wndProc
  windowClass.hInstance     = GetModuleHandleW(nil)
  windowClass.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
  let classNameWide         = +$name
  windowClass.lpszClassName = classNameWide
  windowClass.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr windowClass)

proc pickFileDialog*(hwnd: HWND, save: bool, filterLabel, filterExt, defaultName, defExt: string): string =
  ## Export (save) / import (open) file picker for one file type; "" when
  ## cancelled. `filterLabel`/`filterExt` are one type ("JSON files (*.json)",
  ## "*.json"); an "All files" entry is always appended.
  var pathBuf: array[520, WCHAR]   # in: suggested file name, out: the chosen path
  if save:
    let name = newWideCString(defaultName)
    copyMem(addr pathBuf[0], unsafeAddr name[0], (name.len + 1) * 2)
  var openFileName: OPENFILENAMEW
  openFileName.lStructSize = DWORD(sizeof(OPENFILENAMEW))
  openFileName.hwndOwner   = hwnd
  # newWideCString stops at the first NUL, so build the double-NUL filter by hand
  var filterBuf: seq[WCHAR]
  for part in [filterLabel, filterExt, "All files (*.*)", "*.*"]:
    let wideFilter = newWideCString(part)
    for idx in 0 ..< wideFilter.len: filterBuf.add(WCHAR(wideFilter[idx]))
    filterBuf.add(WCHAR(0))
  filterBuf.add(WCHAR(0))
  # filter list: label NUL pattern NUL ... NUL NUL
  openFileName.lpstrFilter = cast[LPCWSTR](addr filterBuf[0])
  openFileName.lpstrFile   = cast[LPWSTR](addr pathBuf[0])
  openFileName.nMaxFile    = 520
  openFileName.lpstrDefExt = defExt
  # saving asks before overwriting; opening requires an existing file
  openFileName.Flags       = DWORD(if save: OFN_OVERWRITEPROMPT or OFN_PATHMUSTEXIST
                          else: OFN_FILEMUSTEXIST or OFN_PATHMUSTEXIST)
  let dialogResult = if save: GetSaveFileNameW(addr openFileName) else: GetOpenFileNameW(addr openFileName)
  if dialogResult != 0: result = $cast[WideCString](addr pathBuf[0])
