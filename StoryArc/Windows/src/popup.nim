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
  let dc = GetDC(0)
  result = float32(GetDeviceCaps(dc, LOGPIXELSX)) / 96'f32
  ReleaseDC(0, dc)

proc loword(v: int): int = v and 0xffff
proc sx(lp: LPARAM): int = int(cast[int16](lp and 0xffff))
proc sy(lp: LPARAM): int = int(cast[int16]((lp shr 16) and 0xffff))

proc popupMenu*(owner: HWND, items: seq[MenuItem], th: Theme, right, top: int): int

# ---------------------------------------------------------------- menu

proc menuHeight(items: seq[MenuItem]): float32 =
  result = Pad * 2
  for it in items: result += (if it.sep: SepH else: RowH)

proc itemTop(items: seq[MenuItem], idx: int): float32 =
  result = Pad
  for i in 0 ..< idx: result += (if items[i].sep: SepH else: RowH)

proc itemAt(st: MenuState, x, y: float32): int =
  result = -1
  if x < 0 or x >= st.w: return
  var yy = Pad
  for i, it in st.items:
    let hh = if it.sep: SepH else: RowH
    if y >= yy and y < yy + hh: return (if it.sep: -1 else: i)
    yy += hh

proc paintMenu(st: var MenuState) =
  if not st.g.ensureDevice(): return
  let g = st.g
  let p = st.pal
  g.beginDraw()
  g.clear(p.bg)
  g.strokeRect(0.5, 0.5, st.w - 1, st.h - 1, p.border, 1)
  var y = Pad
  for i, it in st.items:
    if it.sep:
      g.line(10, y + 4.5'f32, st.w - 10, y + 4.5'f32, p.border, 1)
      y += SepH
      continue
    if i == st.hot: g.fillRect(4, y, st.w - 8, RowH, p.hot)
    if it.checked:
      g.line(12, y + 14, 15.5'f32, y + 18, p.accent, 1.8)
      g.line(15.5'f32, y + 18, 22, y + 10, p.accent, 1.8)
    let tab = it.label.find('\t')
    let name = if tab >= 0: it.label[0 ..< tab] else: it.label
    g.text(name, g.fmtNorm, 32, y + 5, st.w - 80, 20, p.text)
    if tab >= 0: g.text(it.label[tab + 1 .. ^1], g.fmtSmall, st.w - 48, y + 7, 40, 16, p.dim)
    if it.sub.len > 0:
      g.line(st.w - 18, y + 9, st.w - 13, y + 14, p.dim, 1.6)
      g.line(st.w - 13, y + 14, st.w - 18, y + 19, p.dim, 1.6)
    y += RowH
  if g.endDraw() < 0: st.g.discardDevice()

proc menuState(h: HWND): ptr MenuState = cast[ptr MenuState](GetWindowLongPtr(h, GWLP_USERDATA))

proc menuProc(wnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  let st = menuState(wnd)
  if st == nil: return DefWindowProc(wnd, msg, wp, lp)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(wnd, addr ps)
    paintMenu(st[])
    discard EndPaint(wnd, addr ps)
    return 0
  of WM_MOUSEACTIVATE:
    return MA_NOACTIVATE
  of WM_MOUSEMOVE:
    let h = itemAt(st[], float32(sx(lp)) / st.sc, float32(sy(lp)) / st.sc)
    if h != st.hot:
      st.hot = h
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_LBUTTONDOWN:
    var rc: RECT
    GetClientRect(wnd, addr rc)
    let x = sx(lp)
    let y = sy(lp)
    if x < 0 or y < 0 or x >= rc.right or y >= rc.bottom:
      st.done = true                       # click outside closes the whole menu
      return 0
    let i = itemAt(st[], float32(x) / st.sc, float32(y) / st.sc)
    if i < 0: return 0
    let it = st.items[i]
    if it.sub.len > 0:
      var wr: RECT
      GetWindowRect(wnd, addr wr)
      st.inSub = true
      let r = popupMenu(st.owner, it.sub, st.th, int(wr.left) - 2,
                        int(wr.top) + int(itemTop(st.items, i) * st.sc))
      st.inSub = false
      st.cmd = r
      st.done = true
    elif it.cmd > 0:
      st.cmd = it.cmd
      st.done = true
    return 0
  of WM_TIMER:
    if (GetAsyncKeyState(VK_ESCAPE) and 0x8000) != 0 and not st.inSub: st.done = true
    return 0
  of WM_CAPTURECHANGED:
    if not st.inSub and not st.done and cast[HWND](lp) != wnd: st.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wp, lp)

# ---------------------------------------------------------------- dialog

proc dlgLineH(s: string): float32 =
  if s.len == 0: 10'f32
  elif s.startsWith("# "): 28'f32
  else: 20'f32

proc dlgHeight(lines: seq[string]): float32 =
  result = DlgMargin + 12 + DlgBtnH + DlgMargin
  for s in lines: result += dlgLineH(s)

proc btnRect(st: DlgState): tuple[x, y, w, h: float32] =
  (st.w - DlgMargin - DlgBtnW, st.h - DlgMargin - DlgBtnH, DlgBtnW, DlgBtnH)

proc moreRect(st: DlgState): tuple[x, y, w, h: float32] =
  let b = btnRect(st)
  (b.x - 10 - DlgBtnW, b.y, DlgBtnW, DlgBtnH)

proc viewBottom(st: DlgState): float32 = st.h - DlgMargin - DlgBtnH - 12
proc dlgMaxScroll(st: DlgState): float32 = max(0'f32, st.contentH - (viewBottom(st) - DlgMargin))

proc paintDlg(st: var DlgState) =
  if not st.g.ensureDevice(): return
  let g = st.g
  let p = st.pal
  g.beginDraw()
  g.clear(p.bg)
  var y = DlgMargin - st.scroll
  g.pushClip(0, DlgMargin, st.w, viewBottom(st) - DlgMargin)
  for s in st.lines:
    if y + dlgLineH(s) < DlgMargin or y > viewBottom(st):
      y += dlgLineH(s)
      continue
    if s.len == 0:
      discard
    elif s.startsWith("# "):
      g.text(s[2 .. ^1], g.fmtTitle, DlgMargin, y, st.w - 2 * DlgMargin, 24, p.accent)
    else:
      let tab = s.find('\t')
      if tab >= 0:
        g.text(s[0 ..< tab], g.fmtNorm, DlgMargin, y, st.w - 2 * DlgMargin - 110, 18, p.dim)
        g.text(s[tab + 1 .. ^1], g.fmtNorm, st.w - DlgMargin - 100, y, 100, 18, p.text)
      else:
        g.text(s, g.fmtNorm, DlgMargin, y, st.w - 2 * DlgMargin, 18, p.text)
    y += dlgLineH(s)
  g.popClip()
  if dlgMaxScroll(st) > 0:
    let area = viewBottom(st) - DlgMargin
    let th = max(20'f32, area * area / st.contentH)
    g.fillRect(st.w - 10, DlgMargin + (area - th) * st.scroll / dlgMaxScroll(st), 3, th, p.dim)
  let b = btnRect(st)
  g.fillRect(b.x, b.y, b.w, b.h, if st.okHot: p.accent.withAlpha(0.35) else: p.hot)
  g.strokeRect(b.x + 0.5, b.y + 0.5, b.w - 1, b.h - 1, p.accent, 1)
  g.text("OK", g.fmtBold, b.x + 34, b.y + 5, 40, 20, p.text)
  if st.more.len > 0:
    let m = moreRect(st)
    g.fillRect(m.x, m.y, m.w, m.h, if st.moreHot: p.accent.withAlpha(0.35) else: p.hot)
    g.strokeRect(m.x + 0.5, m.y + 0.5, m.w - 1, m.h - 1, p.border, 1)
    g.text(st.more, g.fmtBold, m.x + 18, m.y + 5, m.w - 20, 20, p.text)
  if g.endDraw() < 0: st.g.discardDevice()

proc dlgProc(wnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  let st = cast[ptr DlgState](GetWindowLongPtr(wnd, GWLP_USERDATA))
  if st == nil: return DefWindowProc(wnd, msg, wp, lp)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(wnd, addr ps)
    paintDlg(st[])
    discard EndPaint(wnd, addr ps)
    return 0
  of WM_SIZE:
    st.g.resize(loword(int(lp)), int((lp shr 16) and 0xffff))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEMOVE, WM_LBUTTONDOWN:
    let x = float32(sx(lp)) / st.sc
    let y = float32(sy(lp)) / st.sc
    let b = btnRect(st[])
    let inside = x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h
    let m = moreRect(st[])
    let inMore = st.more.len > 0 and x >= m.x and x < m.x + m.w and y >= m.y and y < m.y + m.h
    if msg == WM_LBUTTONDOWN:
      if inside: st.done = true
      if inMore:
        st.wantMore = true
        st.done = true
    if inside != st.okHot or inMore != st.moreHot:
      st.okHot = inside
      st.moreHot = inMore
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(cast[int16]((wp shr 16) and 0xffff)) / 120'f32
    st.scroll = clamp(st.scroll - notches * 60, 0'f32, dlgMaxScroll(st[]))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_KEYDOWN:
    if int(wp) == VK_RETURN or int(wp) == VK_ESCAPE or int(wp) == VK_SPACE: st.done = true
    elif int(wp) == VK_DOWN or int(wp) == VK_UP:
      st.scroll = clamp(st.scroll + (if int(wp) == VK_DOWN: 40'f32 else: -40'f32), 0'f32, dlgMaxScroll(st[]))
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_CLOSE:
    st.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wp, lp)

# ---------------------------------------------------------------- feed picker

proc pickBtns(st: PickState): array[2, tuple[x, y, w, h: float32]] =
  let y = PickTop + st.listH + 18
  [(st.w - DlgMargin - 2 * DlgBtnW - 10, y, DlgBtnW, DlgBtnH), (st.w - DlgMargin - DlgBtnW, y, DlgBtnW, DlgBtnH)]

proc pickMaxScroll(st: PickState): float32 = max(0'f32, float32(st.rows.len) * PickRowH - st.listH)

proc pickRowAt(st: PickState, x, y: float32): int =
  if x < DlgMargin or x >= st.w - DlgMargin or y < PickTop or y >= PickTop + st.listH: return -1
  let i = int((y - PickTop + st.scroll) / PickRowH)
  if i >= 0 and i < st.rows.len: i else: -1

proc paintPick(st: var PickState) =
  if not st.g.ensureDevice(): return
  let g = st.g
  let p = st.pal
  g.beginDraw()
  g.clear(p.bg)
  g.text(PickHint, g.fmtSmall, DlgMargin, 20, st.w - 2 * DlgMargin, 16, p.dim)
  g.pushClip(DlgMargin, PickTop, st.w - 2 * DlgMargin, st.listH)
  for i, r in st.rows:
    let y = PickTop + float32(i) * PickRowH - st.scroll
    if y + PickRowH < PickTop or y > PickTop + st.listH: continue
    if i == st.sel: g.fillRect(DlgMargin, y, st.w - 2 * DlgMargin, PickRowH, p.accent.withAlpha(0.28))
    elif i == st.hot: g.fillRect(DlgMargin, y, st.w - 2 * DlgMargin, PickRowH, p.hot)
    let tab = r.find('\t')
    let name = if tab >= 0: r[0 ..< tab] else: r
    g.text(name, g.fmtNorm, DlgMargin + 8, y + 4, st.w - 2 * DlgMargin - 110, 18, p.text)
    if tab >= 0: g.text(r[tab + 1 .. ^1], g.fmtSmall, st.w - DlgMargin - 90, y + 6, 84, 16, p.dim)
  g.popClip()
  if pickMaxScroll(st) > 0:
    let th = max(20'f32, st.listH * st.listH / (float32(st.rows.len) * PickRowH))
    let ty = PickTop + (st.listH - th) * st.scroll / pickMaxScroll(st)
    g.fillRect(st.w - DlgMargin + 6, ty, 3, th, p.dim)
  let bs = pickBtns(st)
  for k, label in ["Remove", "Cancel"]:
    let b = bs[k]
    let enabled = k == 1 or st.sel >= 0
    g.fillRect(b.x, b.y, b.w, b.h, if enabled: p.hot else: p.bg)
    g.strokeRect(b.x + 0.5, b.y + 0.5, b.w - 1, b.h - 1, if enabled: p.accent else: p.border, 1)
    g.text(label, g.fmtBold, b.x + (if k == 0: 22'f32 else: 24'f32), b.y + 5, 60, 20, if enabled: p.text else: p.dim)
  if g.endDraw() < 0: st.g.discardDevice()

proc pickProc(wnd: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  let st = cast[ptr PickState](GetWindowLongPtr(wnd, GWLP_USERDATA))
  if st == nil: return DefWindowProc(wnd, msg, wp, lp)
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(wnd, addr ps)
    paintPick(st[])
    discard EndPaint(wnd, addr ps)
    return 0
  of WM_SIZE:
    st.g.resize(loword(int(lp)), int((lp shr 16) and 0xffff))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEMOVE:
    let h = pickRowAt(st[], float32(sx(lp)) / st.sc, float32(sy(lp)) / st.sc)
    if h != st.hot:
      st.hot = h
      InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_MOUSEWHEEL:
    let notches = float32(cast[int16]((wp shr 16) and 0xffff)) / 120'f32
    st.scroll = clamp(st.scroll - notches * PickRowH * 3, 0'f32, pickMaxScroll(st[]))
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let x = float32(sx(lp)) / st.sc
    let y = float32(sy(lp)) / st.sc
    let r = pickRowAt(st[], x, y)
    if r >= 0:
      st.sel = r
      if msg == WM_LBUTTONDBLCLK: st.done = true
    else:
      let bs = pickBtns(st[])
      for k in 0 .. 1:
        let b = bs[k]
        if x >= b.x and x < b.x + b.w and y >= b.y and y < b.y + b.h:
          if k == 1: st.sel = -1
          if k == 1 or st.sel >= 0: st.done = true
    InvalidateRect(wnd, nil, FALSE)
    return 0
  of WM_KEYDOWN:
    case int(wp)
    of VK_ESCAPE:
      st.sel = -1
      st.done = true
    of VK_RETURN:
      if st.sel >= 0: st.done = true
    of VK_UP:
      st.sel = max(0, st.sel - 1)
      InvalidateRect(wnd, nil, FALSE)
    of VK_DOWN:
      st.sel = min(st.rows.len - 1, st.sel + 1)
      InvalidateRect(wnd, nil, FALSE)
    else: discard
    return 0
  of WM_CLOSE:
    st.sel = -1
    st.done = true
    return 0
  else:
    discard
  DefWindowProc(wnd, msg, wp, lp)

proc registerClasses() =
  if classesReady: return
  classesReady = true
  var wc: WNDCLASSEX
  wc.cbSize = UINT(sizeof(wc))
  wc.hInstance = GetModuleHandle(nil)
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.lpfnWndProc = menuProc
  wc.lpszClassName = L"StoryArcPopupMenu"
  RegisterClassEx(addr wc)
  wc.lpfnWndProc = dlgProc
  wc.lpszClassName = L"StoryArcDialog"
  RegisterClassEx(addr wc)
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = pickProc
  wc.lpszClassName = L"StoryArcPicker"
  RegisterClassEx(addr wc)

proc pump(done: ptr bool) =
  var m: MSG
  while not done[]:
    let r = GetMessage(addr m, 0, 0, 0)
    if r <= 0:
      if r == 0: PostQuitMessage(int32(m.wParam))   # WM_QUIT arrived while modal: pass it on
      break
    TranslateMessage(addr m)
    DispatchMessage(addr m)

# ---------------------------------------------------------------- public

proc popupMenu*(owner: HWND, items: seq[MenuItem], th: Theme, right, top: int): int =
  ## Returns the cmd of the chosen item, 0 if dismissed. (right, top) are screen pixels: right edge and top edge.
  registerClasses()
  var st = MenuState(items: items, th: th, hot: -1, owner: owner, sc: screenDpi())
  st.w = MenuW
  st.h = menuHeight(items)
  let wpx = int(st.w * st.sc)
  let hpx = int(st.h * st.sc)
  let x = max(0, right - wpx)
  let y = max(0, min(top, int(GetSystemMetrics(SM_CYSCREEN)) - hpx))
  let h = CreateWindowEx(WS_EX_TOOLWINDOW or WS_EX_TOPMOST or WS_EX_NOACTIVATE, L"StoryArcPopupMenu", L"",
                         WS_POPUP, int32(x), int32(y), int32(wpx), int32(hpx), owner, 0, GetModuleHandle(nil), nil)
  if h == 0: return 0
  st.hwnd = h
  if not st.g.initGfx(h):
    DestroyWindow(h)
    return 0
  discard st.g.setGlass(th.glass)
  st.pal = palette(st.g.glassOn, th.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr st))
  ShowWindow(h, SW_SHOWNOACTIVATE)
  UpdateWindow(h)
  SetCapture(h)
  SetTimer(h, TmrEsc, 40, nil)
  pump(addr st.done)
  KillTimer(h, TmrEsc)
  ReleaseCapture()
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  st.g.dispose()
  st.cmd

proc showDialog*(owner: HWND, title: string, lines: seq[string], th: Theme, more = "", width = DlgW): bool =
  ## Modal info box (scrolls when taller than 80% of the screen). Lines: "# text" = heading, "" = gap,
  ## "label\tvalue" = two columns, otherwise plain text. With `more` a second button; true if it was pressed.
  registerClasses()
  var st = DlgState(lines: lines, more: more, th: th, sc: screenDpi())
  st.w = width
  st.h = dlgHeight(lines)
  st.contentH = st.h - (DlgMargin + 12 + DlgBtnH + DlgMargin) + DlgMargin
  st.h = min(st.h, float32(GetSystemMetrics(SM_CYSCREEN)) * 0.8'f32 / st.sc)
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  var rc = RECT(left: 0, top: 0, right: LONG(st.w * st.sc), bottom: LONG(st.h * st.sc))
  AdjustWindowRectEx(addr rc, style, FALSE, 0)
  var orc: RECT
  GetWindowRect(owner, addr orc)
  let ww = rc.right - rc.left
  let wh = rc.bottom - rc.top
  let x = max(0, int(orc.left) + (int(orc.right - orc.left) - int(ww)) div 2)
  let y = max(0, int(orc.top) + (int(orc.bottom - orc.top) - int(wh)) div 2)
  let h = CreateWindowEx(0, L"StoryArcDialog", title, style, int32(x), int32(y), ww, wh, owner, 0,
                         GetModuleHandle(nil), nil)
  if h == 0: return false
  st.hwnd = h
  if not st.g.initGfx(h):
    DestroyWindow(h)
    return false
  useDarkTitleBar(h)
  discard st.g.setGlass(th.glass)
  st.pal = palette(st.g.glassOn, th.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr st))
  EnableWindow(owner, FALSE)
  ShowWindow(h, SW_SHOW)
  UpdateWindow(h)
  SetFocus(h)
  pump(addr st.done)
  EnableWindow(owner, TRUE)
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  SetForegroundWindow(owner)
  st.g.dispose()
  st.wantMore

proc pickFeed*(owner: HWND, title: string, rows: seq[string], th: Theme): int =
  ## Modal list; returns the index of the chosen row, -1 if cancelled. Rows: "name\tvalue".
  registerClasses()
  var st = PickState(rows: rows, th: th, sel: -1, hot: -1, sc: screenDpi())
  st.listH = float32(min(rows.len, PickMaxRows)) * PickRowH
  st.w = PickW
  st.h = PickTop + st.listH + 18 + DlgBtnH + DlgMargin
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  var rc = RECT(left: 0, top: 0, right: LONG(st.w * st.sc), bottom: LONG(st.h * st.sc))
  AdjustWindowRectEx(addr rc, style, FALSE, 0)
  var orc: RECT
  GetWindowRect(owner, addr orc)
  let ww = rc.right - rc.left
  let wh = rc.bottom - rc.top
  let x = max(0, int(orc.left) + (int(orc.right - orc.left) - int(ww)) div 2)
  let y = max(0, int(orc.top) + (int(orc.bottom - orc.top) - int(wh)) div 2)
  let h = CreateWindowEx(0, L"StoryArcPicker", title, style, int32(x), int32(y), ww, wh, owner, 0,
                         GetModuleHandle(nil), nil)
  if h == 0: return -1
  st.hwnd = h
  if not st.g.initGfx(h):
    DestroyWindow(h)
    return -1
  useDarkTitleBar(h)
  discard st.g.setGlass(th.glass)
  st.pal = palette(st.g.glassOn, th.alpha)
  SetWindowLongPtr(h, GWLP_USERDATA, cast[LONG_PTR](addr st))
  EnableWindow(owner, FALSE)
  ShowWindow(h, SW_SHOW)
  UpdateWindow(h)
  SetFocus(h)
  pump(addr st.done)
  EnableWindow(owner, TRUE)
  SetWindowLongPtr(h, GWLP_USERDATA, 0)
  DestroyWindow(h)
  SetForegroundWindow(owner)
  st.g.dispose()
  st.sel
