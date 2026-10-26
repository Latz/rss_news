## Dark, glass-aware replacements for the native popup menu and message boxes (the native ones are always light).
## Own top-level windows drawn with Direct2D (gfx.nim), each with its own Gfx; frosted glass like the main window.
## Both functions are modal: they run a nested message loop until the window is dismissed.
import std/strutils
import winim/lean
import gfx, glass

type
  Theme* = object
    glass*: bool             ## frosted glass wanted (the window falls back to opaque when the DWM refuses)
    alpha*: float32          ## opacity of the tint, 0.25 .. 1

  MenuItem* = object
    label*: string           ## "text" or "text\thint" (hint drawn dim on the right)
    cmd*: int                ## > 0, returned by popupMenu
    checked*: bool
    sep*: bool               ## separator line instead of an item
    sub*: seq[MenuItem]      ## opens a submenu to the left

  Pal = object
    bg, hot, border, text, dim, accent: Color

  MenuState = object
    g: Gfx
    pal: Pal
    th: Theme
    items: seq[MenuItem]
    hwnd, owner: HWND
    hot, cmd: int
    done, inSub: bool
    w, h, sc: float32        ## DIP size and px per DIP

  DlgState = object
    g: Gfx
    pal: Pal
    th: Theme
    lines: seq[string]
    more: string             ## label of the optional second button ("" = none)
    hwnd: HWND
    done, okHot, moreHot, wantMore: bool
    scroll, contentH: float32
    w, h, sc: float32

  PickState = object
    g: Gfx
    pal: Pal
    th: Theme
    rows: seq[string]
    hwnd: HWND
    done: bool
    sel, hot: int            ## selected / hovered row, -1 = none
    scroll: float32          ## DIP offset of the list
    listH, w, h, sc: float32

const
  PickW = 480'f32
  PickRowH = 26'f32
  PickTop = 48'f32
  PickMaxRows = 12
  PickHint = "Removes the feed for StoryArc only. Other programs keep it."

const
  RowH = 28'f32
  SepH = 9'f32
  Pad = 6'f32
  MenuW = 250'f32
  TmrEsc = 1
  DlgW = 440'f32
  DlgMargin = 24'f32
  DlgBtnW = 90'f32
  DlgBtnH = 30'f32

var classesReady = false

proc palette(glassOn: bool, alpha: float32): Pal =
  if glassOn:
    Pal(bg: hex(0x12141a'u32, max(alpha, 0.55'f32)), hot: hex(0xffffff'u32, 0.10), border: hex(0xffffff'u32, 0.22),
        text: hex(0xdde1e8'u32), dim: hex(0x7d8696'u32), accent: hex(0xffb454'u32))
  else:
    Pal(bg: hex(0x1a1d25'u32), hot: hex(0x2c3242'u32), border: hex(0x3a4152'u32),
        text: hex(0xdde1e8'u32), dim: hex(0x7d8696'u32), accent: hex(0xffb454'u32))

proc screenDpi(): float32 =
  let screenDc = GetDC(0)
  result = float32(GetDeviceCaps(screenDc, LOGPIXELSX)) / 96'f32
  ReleaseDC(0, screenDc)

proc loword(value: int): int = value and 0xffff
proc sx(lParam: LPARAM): int = int(cast[int16](lParam and 0xffff))
proc sy(lParam: LPARAM): int = int(cast[int16]((lParam shr 16) and 0xffff))

proc popupMenu*(owner: HWND, items: seq[MenuItem], theme: Theme, right, top: int): int

# ---------------------------------------------------------------- menu

proc menuHeight(items: seq[MenuItem]): float32 =
  result = Pad * 2
  for item in items: result += (if item.sep: SepH else: RowH)

proc itemTop(items: seq[MenuItem], idx: int): float32 =
  result = Pad
  for i in 0 ..< idx: result += (if items[i].sep: SepH else: RowH)

proc itemAt(state: MenuState, x, y: float32): int =
  result = -1
  if x < 0 or x >= state.w: return
  var rowY = Pad
  for i, item in state.items:
    let rowHeight = if item.sep: SepH else: RowH
    if y >= rowY and y < rowY + rowHeight: return (if item.sep: -1 else: i)
    rowY += rowHeight

proc paintMenu(state: var MenuState) =
  if not state.g.ensureDevice(): return
  let gfx = state.g
  let palette = state.pal
  gfx.beginDraw()
  gfx.clear(palette.bg)
  gfx.strokeRect(0.5, 0.5, state.w - 1, state.h - 1, palette.border, 1)
  var y = Pad
  for i, item in state.items:
    if item.sep:
      gfx.line(10, y + 4.5'f32, state.w - 10, y + 4.5'f32, palette.border, 1)
      y += SepH
      continue
    if i == state.hot: gfx.fillRect(4, y, state.w - 8, RowH, palette.hot)
    if item.checked:
      gfx.line(12, y + 14, 15.5'f32, y + 18, palette.accent, 1.8)
      gfx.line(15.5'f32, y + 18, 22, y + 10, palette.accent, 1.8)
    let tab = item.label.find('\t')
    let name = if tab >= 0: item.label[0 ..< tab] else: item.label
    gfx.text(name, gfx.fmtNorm, 32, y + 5, state.w - 80, 20, palette.text)
    if tab >= 0: gfx.text(item.label[tab + 1 .. ^1], gfx.fmtSmall, state.w - 48, y + 7, 40, 16, palette.dim)
    if item.sub.len > 0:
      gfx.line(state.w - 18, y + 9, state.w - 13, y + 14, palette.dim, 1.6)
      gfx.line(state.w - 13, y + 14, state.w - 18, y + 19, palette.dim, 1.6)
    y += RowH
  if gfx.endDraw() < 0: state.g.discardDevice()

proc menuState(h: HWND): ptr MenuState = cast[ptr MenuState](GetWindowLongPtr(h, GWLP_USERDATA))

proc menuProc(wnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let state = menuState(wnd)
  if state == nil: return DefWindowProc(wnd, msg, wParam, lParam)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(wnd, addr paintStruct)
    paintMenu(state[])
    discard EndPaint(wnd, addr paintStruct)
    return 0
  of WM_MOUSEACTIVATE:
    return MA_NOACTIVATE
  of WM_MOUSEMOVE:
    let h = itemAt(state[], float32(sx(lParam)) / state.sc, float32(sy(lParam)) / state.sc)
    if h != state.hot:
      state.hot = h
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_LBUTTONDOWN:
    var rect: RECT
    GetClientRect(wnd, addr rect)
    let x = sx(lParam)
    let y = sy(lParam)
    if x < 0 or y < 0 or x >= rect.right or y >= rect.bottom:
      state.done = true                       # click outside closes the whole menu
      return 0
    let i = itemAt(state[], float32(x) / state.sc, float32(y) / state.sc)
    if i < 0: return 0
    let item = state.items[i]
    if item.sub.len > 0:
      var windowRect: RECT
      GetWindowRect(wnd, addr windowRect)
      state.inSub = true
      let row = popupMenu(state.owner, item.sub, state.th, int(windowRect.left) - 2,
                        int(windowRect.top) + int(itemTop(state.items, i) * state.sc))
      state.inSub = false
      state.cmd = row
      state.done = true
    elif item.cmd > 0:
      state.cmd = item.cmd
      state.done = true
    return 0
  of WM_TIMER:
    if (GetAsyncKeyState(VK_ESCAPE) and 0x8000) != 0 and not state.inSub: state.done = true
    return 0
  of WM_CAPTURECHANGED:
    if not state.inSub and not state.done and cast[HWND](lParam) != wnd: state.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wParam, lParam)

# ---------------------------------------------------------------- dialog

proc dlgLineH(text: string): float32 =
  if text.len == 0: 10'f32
  elif text.startsWith("# "): 28'f32
  else: 20'f32

proc dlgHeight(lines: seq[string]): float32 =
  result = DlgMargin + 12 + DlgBtnH + DlgMargin
  for text in lines: result += dlgLineH(text)

proc btnRect(state: DlgState): tuple[x, y, w, h: float32] =
  (state.w - DlgMargin - DlgBtnW, state.h - DlgMargin - DlgBtnH, DlgBtnW, DlgBtnH)

proc moreRect(state: DlgState): tuple[x, y, w, h: float32] =
  let button = btnRect(state)
  (button.x - 10 - DlgBtnW, button.y, DlgBtnW, DlgBtnH)

proc viewBottom(state: DlgState): float32 = state.h - DlgMargin - DlgBtnH - 12
proc dlgMaxScroll(state: DlgState): float32 = max(0'f32, state.contentH - (viewBottom(state) - DlgMargin))

proc paintDlg(state: var DlgState) =
  if not state.g.ensureDevice(): return
  let gfx = state.g
  let palette = state.pal
  gfx.beginDraw()
  gfx.clear(palette.bg)
  var y = DlgMargin - state.scroll
  gfx.pushClip(0, DlgMargin, state.w, viewBottom(state) - DlgMargin)
  for text in state.lines:
    if y + dlgLineH(text) < DlgMargin or y > viewBottom(state):
      y += dlgLineH(text)
      continue
    if text.len == 0:
      discard
    elif text.startsWith("# "):
      gfx.text(text[2 .. ^1], gfx.fmtTitle, DlgMargin, y, state.w - 2 * DlgMargin, 24, palette.accent)
    else:
      let tab = text.find('\t')
      if tab >= 0:
        gfx.text(text[0 ..< tab], gfx.fmtNorm, DlgMargin, y, state.w - 2 * DlgMargin - 110, 18, palette.dim)
        gfx.text(text[tab + 1 .. ^1], gfx.fmtNorm, state.w - DlgMargin - 100, y, 100, 18, palette.text)
      else:
        gfx.text(text, gfx.fmtNorm, DlgMargin, y, state.w - 2 * DlgMargin, 18, palette.text)
    y += dlgLineH(text)
  gfx.popClip()
  if dlgMaxScroll(state) > 0:
    let area = viewBottom(state) - DlgMargin
    let thumbHeight = max(20'f32, area * area / state.contentH)
    gfx.fillRect(state.w - 10, DlgMargin + (area - thumbHeight) * state.scroll / dlgMaxScroll(state), 3, thumbHeight, palette.dim)
  let button = btnRect(state)
  gfx.fillRect(button.x, button.y, button.w, button.h, if state.okHot: palette.accent.withAlpha(0.35) else: palette.hot)
  gfx.strokeRect(button.x + 0.5, button.y + 0.5, button.w - 1, button.h - 1, palette.accent, 1)
  gfx.text("OK", gfx.fmtBold, button.x + 34, button.y + 5, 40, 20, palette.text)
  if state.more.len > 0:
    let moreBox = moreRect(state)
    gfx.fillRect(moreBox.x, moreBox.y, moreBox.w, moreBox.h, if state.moreHot: palette.accent.withAlpha(0.35) else: palette.hot)
    gfx.strokeRect(moreBox.x + 0.5, moreBox.y + 0.5, moreBox.w - 1, moreBox.h - 1, palette.border, 1)
    gfx.text(state.more, gfx.fmtBold, moreBox.x + 18, moreBox.y + 5, moreBox.w - 20, 20, palette.text)
  if gfx.endDraw() < 0: state.g.discardDevice()

proc dlgProc(wnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let state = cast[ptr DlgState](GetWindowLongPtr(wnd, GWLP_USERDATA))
  if state == nil: return DefWindowProc(wnd, msg, wParam, lParam)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(wnd, addr paintStruct)
    paintDlg(state[])
    discard EndPaint(wnd, addr paintStruct)
    return 0
  of WM_SIZE:
    state.g.resize(loword(int(lParam)), int((lParam shr 16) and 0xffff))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEMOVE, WM_LBUTTONDOWN:
    let x = float32(sx(lParam)) / state.sc
    let y = float32(sy(lParam)) / state.sc
    let button = btnRect(state[])
    let inside = x >= button.x and x < button.x + button.w and y >= button.y and y < button.y + button.h
    let moreBox = moreRect(state[])
    let inMore = state.more.len > 0 and x >= moreBox.x and x < moreBox.x + moreBox.w and y >= moreBox.y and y < moreBox.y + moreBox.h
    if msg == WM_LBUTTONDOWN:
      if inside: state.done = true
      if inMore:
        state.wantMore = true
        state.done = true
    if inside != state.okHot or inMore != state.moreHot:
      state.okHot = inside
      state.moreHot = inMore
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(cast[int16]((wParam shr 16) and 0xffff)) / 120'f32
    state.scroll = clamp(state.scroll - notches * 60, 0'f32, dlgMaxScroll(state[]))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_KEYDOWN:
    if int(wParam) == VK_RETURN or int(wParam) == VK_ESCAPE or int(wParam) == VK_SPACE: state.done = true
    elif int(wParam) == VK_DOWN or int(wParam) == VK_UP:
      state.scroll = clamp(state.scroll + (if int(wParam) == VK_DOWN: 40'f32 else: -40'f32), 0'f32, dlgMaxScroll(state[]))
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_CLOSE:
    state.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wParam, lParam)

# ---------------------------------------------------------------- feed picker

proc pickBtns(state: PickState): array[2, tuple[x, y, w, h: float32]] =
  let y = PickTop + state.listH + 18
  [(state.w - DlgMargin - 2 * DlgBtnW - 10, y, DlgBtnW, DlgBtnH), (state.w - DlgMargin - DlgBtnW, y, DlgBtnW, DlgBtnH)]

proc pickMaxScroll(state: PickState): float32 = max(0'f32, float32(state.rows.len) * PickRowH - state.listH)

proc pickRowAt(state: PickState, x, y: float32): int =
  if x < DlgMargin or x >= state.w - DlgMargin or y < PickTop or y >= PickTop + state.listH: return -1
  let i = int((y - PickTop + state.scroll) / PickRowH)
  if i >= 0 and i < state.rows.len: i else: -1

proc paintPick(state: var PickState) =
  if not state.g.ensureDevice(): return
  let gfx = state.g
  let palette = state.pal
  gfx.beginDraw()
  gfx.clear(palette.bg)
  gfx.text(PickHint, gfx.fmtSmall, DlgMargin, 20, state.w - 2 * DlgMargin, 16, palette.dim)
  gfx.pushClip(DlgMargin, PickTop, state.w - 2 * DlgMargin, state.listH)
  for i, row in state.rows:
    let y = PickTop + float32(i) * PickRowH - state.scroll
    if y + PickRowH < PickTop or y > PickTop + state.listH: continue
    if i == state.sel: gfx.fillRect(DlgMargin, y, state.w - 2 * DlgMargin, PickRowH, palette.accent.withAlpha(0.28))
    elif i == state.hot: gfx.fillRect(DlgMargin, y, state.w - 2 * DlgMargin, PickRowH, palette.hot)
    let tab = row.find('\t')
    let name = if tab >= 0: row[0 ..< tab] else: row
    gfx.text(name, gfx.fmtNorm, DlgMargin + 8, y + 4, state.w - 2 * DlgMargin - 110, 18, palette.text)
    if tab >= 0: gfx.text(row[tab + 1 .. ^1], gfx.fmtSmall, state.w - DlgMargin - 90, y + 6, 84, 16, palette.dim)
  gfx.popClip()
  if pickMaxScroll(state) > 0:
    let thumbHeight = max(20'f32, state.listH * state.listH / (float32(state.rows.len) * PickRowH))
    let ty = PickTop + (state.listH - thumbHeight) * state.scroll / pickMaxScroll(state)
    gfx.fillRect(state.w - DlgMargin + 6, ty, 3, thumbHeight, palette.dim)
  let buttons = pickBtns(state)
  for k, label in ["Remove", "Cancel"]:
    let button = buttons[k]
    let enabled = k == 1 or state.sel >= 0
    gfx.fillRect(button.x, button.y, button.w, button.h, if enabled: palette.hot else: palette.bg)
    gfx.strokeRect(button.x + 0.5, button.y + 0.5, button.w - 1, button.h - 1, if enabled: palette.accent else: palette.border, 1)
    gfx.text(label, gfx.fmtBold, button.x + (if k == 0: 22'f32 else: 24'f32), button.y + 5, 60, 20, if enabled: palette.text else: palette.dim)
  if gfx.endDraw() < 0: state.g.discardDevice()

proc pickProc(wnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let state = cast[ptr PickState](GetWindowLongPtr(wnd, GWLP_USERDATA))
  if state == nil: return DefWindowProc(wnd, msg, wParam, lParam)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var paintStruct: PAINTSTRUCT
    discard BeginPaint(wnd, addr paintStruct)
    paintPick(state[])
    discard EndPaint(wnd, addr paintStruct)
    return 0
  of WM_SIZE:
    state.g.resize(loword(int(lParam)), int((lParam shr 16) and 0xffff))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEMOVE:
    let h = pickRowAt(state[], float32(sx(lParam)) / state.sc, float32(sy(lParam)) / state.sc)
    if h != state.hot:
      state.hot = h
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(cast[int16]((wParam shr 16) and 0xffff)) / 120'f32
    state.scroll = clamp(state.scroll - notches * PickRowH * 3, 0'f32, pickMaxScroll(state[]))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let x = float32(sx(lParam)) / state.sc
    let y = float32(sy(lParam)) / state.sc
    let row = pickRowAt(state[], x, y)
    if row >= 0:
      state.sel = row
      if msg == WM_LBUTTONDBLCLK: state.done = true
    else:
      let buttons = pickBtns(state[])
      for k in 0 .. 1:
        let button = buttons[k]
        if x >= button.x and x < button.x + button.w and y >= button.y and y < button.y + button.h:
          if k == 1: state.sel = -1
          if k == 1 or state.sel >= 0: state.done = true
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_KEYDOWN:
    case int(wParam)
    of VK_ESCAPE:
      state.sel = -1
      state.done = true
    of VK_RETURN:
      if state.sel >= 0: state.done = true
    of VK_UP:
      state.sel = max(0, state.sel - 1)
      InvalidateRect(wnd, nil, FALSE)
    of VK_DOWN:
      state.sel = min(state.rows.len - 1, state.sel + 1)
      InvalidateRect(wnd, nil, FALSE)
    else: discard
    return 0
  of WM_CLOSE:
    state.sel = -1
    state.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wParam, lParam)

proc registerClasses() =
  if classesReady: return
  classesReady = true
  var windowClass: WNDCLASSEX
  windowClass.cbSize = UINT(sizeof(windowClass))
  windowClass.hInstance = GetModuleHandle(nil)
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.lpfnWndProc = menuProc
  windowClass.lpszClassName = L"StoryArcPopupMenu"
  RegisterClassEx(addr windowClass)
  windowClass.lpfnWndProc = dlgProc
  windowClass.lpszClassName = L"StoryArcDialog"
  RegisterClassEx(addr windowClass)
  windowClass.style = CS_DBLCLKS
  windowClass.lpfnWndProc = pickProc
  windowClass.lpszClassName = L"StoryArcPicker"
  RegisterClassEx(addr windowClass)

proc pump(done: ptr bool) =
  var message: MSG
  while not done[]:
    let row = GetMessage(addr message, 0, 0, 0)
    if row <= 0:
      if row == 0: PostQuitMessage(int32(message.wParam))   # WM_QUIT arrived while modal: pass it on
      break
    TranslateMessage(addr message)
    DispatchMessage(addr message)

# ---------------------------------------------------------------- public

proc popupMenu*(owner: HWND, items: seq[MenuItem], theme: Theme, right, top: int): int =
  ## Returns the cmd of the chosen item, 0 if dismissed. (right, top) are screen pixels: right edge and top edge.
  registerClasses()
  var state = MenuState(items: items, th: theme, hot: -1, owner: owner, sc: screenDpi())
  state.w = MenuW
  state.h = menuHeight(items)
  let wpx = int(state.w * state.sc)
  let hpx = int(state.h * state.sc)
  let x = max(0, right - wpx)
  let y = max(0, min(top, int(GetSystemMetrics(SM_CYSCREEN)) - hpx))
  let h = CreateWindowEx(WS_EX_TOOLWINDOW or WS_EX_TOPMOST or WS_EX_NOACTIVATE, L"StoryArcPopupMenu", L"",
                         WS_POPUP, int32(x), int32(y), int32(wpx), int32(hpx), owner, 0, GetModuleHandle(nil), nil)
  if h == 0: return 0
  state.hwnd = h
  if not state.g.initGfx(h):
    DestroyWindow(h)
    return 0
  discard state.g.setGlass(theme.glass)
  state.pal = palette(state.g.glassOn, theme.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr state))
  ShowWindow(h, SW_SHOWNOACTIVATE)
  UpdateWindow(h)
  SetCapture(h)
  SetTimer(h, TmrEsc, 40, nil)
  pump(addr state.done)
  KillTimer(h, TmrEsc)
  ReleaseCapture()
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  state.g.dispose()
  state.cmd

proc showDialog*(owner: HWND, title: string, lines: seq[string], theme: Theme, more = "", width = DlgW): bool =
  ## Modal info box (scrolls when taller than 80% of the screen). Lines: "# text" = heading, "" = gap,
  ## "label\tvalue" = two columns, otherwise plain text. With `more` a second button; true if it was pressed.
  registerClasses()
  var state = DlgState(lines: lines, more: more, th: theme, sc: screenDpi())
  state.w = width
  state.h = dlgHeight(lines)
  state.contentH = state.h - (DlgMargin + 12 + DlgBtnH + DlgMargin) + DlgMargin
  state.h = min(state.h, float32(GetSystemMetrics(SM_CYSCREEN)) * 0.8'f32 / state.sc)
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  var rect = RECT(left: 0, top: 0, right: LONG(state.w * state.sc), bottom: LONG(state.h * state.sc))
  AdjustWindowRectEx(addr rect, style, FALSE, 0)
  var orc: RECT
  GetWindowRect(owner, addr orc)
  let windowWidth = rect.right - rect.left
  let windowHeight = rect.bottom - rect.top
  let x = max(0, int(orc.left) + (int(orc.right - orc.left) - int(windowWidth)) div 2)
  let y = max(0, int(orc.top) + (int(orc.bottom - orc.top) - int(windowHeight)) div 2)
  let h = CreateWindowEx(0, L"StoryArcDialog", title, style, int32(x), int32(y), windowWidth, windowHeight, owner, 0,
                         GetModuleHandle(nil), nil)
  if h == 0: return false
  state.hwnd = h
  if not state.g.initGfx(h):
    DestroyWindow(h)
    return false
  useDarkTitleBar(h)
  discard state.g.setGlass(theme.glass)
  state.pal = palette(state.g.glassOn, theme.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr state))
  EnableWindow(owner, FALSE)
  ShowWindow(h, SW_SHOW)
  UpdateWindow(h)
  SetFocus(h)
  pump(addr state.done)
  EnableWindow(owner, TRUE)
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  SetForegroundWindow(owner)
  state.g.dispose()
  state.wantMore

proc pickFeed*(owner: HWND, title: string, rows: seq[string], theme: Theme): int =
  ## Modal list; returns the index of the chosen row, -1 if cancelled. Rows: "name\tvalue".
  registerClasses()
  var state = PickState(rows: rows, th: theme, sel: -1, hot: -1, sc: screenDpi())
  state.listH = float32(min(rows.len, PickMaxRows)) * PickRowH
  state.w = PickW
  state.h = PickTop + state.listH + 18 + DlgBtnH + DlgMargin
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  var rect = RECT(left: 0, top: 0, right: LONG(state.w * state.sc), bottom: LONG(state.h * state.sc))
  AdjustWindowRectEx(addr rect, style, FALSE, 0)
  var orc: RECT
  GetWindowRect(owner, addr orc)
  let windowWidth = rect.right - rect.left
  let windowHeight = rect.bottom - rect.top
  let x = max(0, int(orc.left) + (int(orc.right - orc.left) - int(windowWidth)) div 2)
  let y = max(0, int(orc.top) + (int(orc.bottom - orc.top) - int(windowHeight)) div 2)
  let h = CreateWindowEx(0, L"StoryArcPicker", title, style, int32(x), int32(y), windowWidth, windowHeight, owner, 0,
                         GetModuleHandle(nil), nil)
  if h == 0: return -1
  state.hwnd = h
  if not state.g.initGfx(h):
    DestroyWindow(h)
    return -1
  useDarkTitleBar(h)
  discard state.g.setGlass(theme.glass)
  state.pal = palette(state.g.glassOn, theme.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr state))
  EnableWindow(owner, FALSE)
  ShowWindow(h, SW_SHOW)
  UpdateWindow(h)
  SetFocus(h)
  pump(addr state.done)
  EnableWindow(owner, TRUE)
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  SetForegroundWindow(owner)
  state.g.dispose()
  state.sel
