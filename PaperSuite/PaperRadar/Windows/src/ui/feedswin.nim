## The feed manager window of PaperRadar: a second window in the look of the main grid (black, amber, Consolas rows,
## keyboard first) that lists the feeds, switches them on and off, deletes them and adds new ones by address (the
## address is checked before it is accepted). Every change is handed to `onChange` at once, there is no OK button.
##
##   openFeedsWindow(mainWindow, userAgent, rowsOfTheFeeds, onChange)   # returns at once; the message loop runs it
import std/[strutils, unicode]
import winim/lean
import feedcore/[feedrules, fetcher]
import gfx/[com, d2d, dwrite, theme]
import feedsmodel, grid_renderer

type
  FeedsWindow = ref object
    hwnd: HWND
    owner: HWND
    canvas: Canvas
    dw: DWrite
    fonts: GridFonts
    dpi: float32
    s: FeedsState
    userAgent: string
    onChange: proc (rows: seq[FeedRow])
    texts: FeedTexts

  FeedCheck* = proc (url: string): tuple[status, title: string]

const
  ClassName = "PaperRadarFeeds"
  WmDpiChanged = 0x02E0
  CheckTimeoutSec = 10
  Hints = "j/k move   space on/off   d d delete   a add   q close"

var
  inst: FeedsWindow
  checkFeedHook*: FeedCheck      ## self test: answers without the network (nil = the real check)

proc getDpiForWindow(h: HWND): uint32 {.stdcall, dynlib: "user32", importc: "GetDpiForWindow".}

proc feedsWindow*(): HWND =
  ## The open window, 0 if none (self test).
  if inst != nil: inst.hwnd else: HWND(0)

func hDip(w: FeedsWindow): float32 = w.canvas.heightDip
func wDip(w: FeedsWindow): float32 = w.canvas.widthDip

proc invalidate(w: FeedsWindow) = discard InvalidateRect(w.hwnd, nil, FALSE)

proc apply(w: FeedsWindow) =
  if w.onChange != nil: w.onChange(cleanFeedRows(w.s.rows))

# ---- painting -----------------------------------------------------------------------------------------------------

proc paint(w: FeedsWindow) =
  let c = w.canvas
  let f = w.fonts
  let s = w.s
  let width = c.widthDip
  let h = c.heightDip
  c.beginDraw()
  c.clear(rgb8(pal.bgCol))
  # header
  c.fillRect(rect(0, 0, width, HeaderH), rgb8(pal.headBgCol))
  c.fillRect(rect(0, HeaderH - 1, width, HeaderH), rgb8(pal.lineCol))
  let nameX = 64'f32
  let urlX = nameX + 220
  c.drawText("ON", f.head, rect(Pad, 0, nameX, HeaderH), rgb8(pal.amberCol))
  c.drawText("NAME", f.head, rect(nameX, 0, urlX, HeaderH), rgb8(pal.amberCol))
  c.drawText("ADDRESS", f.head, rect(urlX, 0, width, HeaderH), rgb8(pal.amberCol))
  # rows
  let vis = visibleRows(h)
  for r in 0 ..< vis:
    let i = s.scroll + r
    if i >= s.rows.len: break
    let y = HeaderH + r.float32 * RowH
    let row = s.rows[i]
    if i == s.selected:
      c.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowSelCol))
      c.fillRect(rect(0, y, 3, y + RowH), rgb8(pal.amberCol))
    elif (i and 1) == 1:
      c.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowAltCol))
    c.drawText(if row.enabled: "[x]" else: "[ ]", f.left, rect(Pad, y, nameX, y + RowH),
               rgb8(if row.enabled: pal.greenCol else: pal.textLoCol))
    c.drawText(row.name, if row.enabled: f.bold else: f.left, rect(nameX, y, urlX - 8, y + RowH),
               rgb8(if row.enabled: pal.textHiCol else: pal.textLoCol), clip = true)
    c.drawText(row.url, f.left, rect(urlX, y, width - Pad, y + RowH), rgb8(if row.enabled: pal.textMidCol else: pal.textLoCol), clip = true)
  if s.rows.len == 0:
    c.drawText("No feeds: press a to add one by its address", f.left, rect(Pad, HeaderH + 8, width, HeaderH + 8 + RowH),
               rgb8(pal.textLoCol))
  if s.rows.len > vis:
    let trackH = vis.float32 * RowH
    let thumbH = max(16'f32, trackH * vis.float32 / s.rows.len.float32)
    let thumbT = HeaderH + (trackH - thumbH) * s.scroll.float32 / max(1, s.rows.len - vis).float32
    c.fillRect(rect(width - 4, thumbT, width, thumbT + thumbH), rgb8(pal.amberCol, 0.45))
  # status bar
  let sy = h - StatusH
  c.fillRect(rect(0, sy, width, h), rgb8(pal.headBgCol))
  c.fillRect(rect(0, sy, width, sy + 1), rgb8(pal.lineCol))
  let left = rect(Pad, sy, width - 120, h)
  if s.adding:
    c.drawText("add> " & s.input & "_", f.status, left, rgb8(pal.amberCol), clip = true)
  else:
    c.drawText(if s.status.len > 0: s.status else: Hints, f.status, left, rgb8(pal.textMidCol), clip = true)
  var on = 0
  for r in s.rows:
    if r.enabled: inc on
  c.drawText($on & "/" & $s.rows.len & " on", f.right, rect(width - 120, sy, width - Pad, h), rgb8(pal.amberCol))
  if c.endDraw() == RecreateTarget:
    c.recreate()
    w.invalidate()

# ---- adding a feed ------------------------------------------------------------------------------------------------

proc addTyped(w: FeedsWindow) =
  ## Enter in the address line: form and duplicate check, then the feed is fetched once to see that it is a feed.
  let url = w.s.input.strip
  if not w.s.addable(url):
    w.s.status = w.texts.invalidOrDuplicate
    return
  w.s.status = w.texts.checking
  w.invalidate()
  discard UpdateWindow(w.hwnd)                    # the message is on screen while the request blocks
  let previous = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  let outcome = if checkFeedHook != nil: checkFeedHook(url)
                else: checkFeed(url, CheckTimeoutSec, w.userAgent, "")
  discard SetCursor(previous)
  let problem = feedCheckMessage(outcome.status, w.texts)
  if problem.len > 0:
    w.s.status = problem
    return
  w.s.addFeedRow(url, outcome.title, w.hDip)
  w.s.status = w.texts.found.replace("{0}", w.s.rows[w.s.selected].name)
  w.apply()

proc act(w: FeedsWindow, a: FeedsAction) =
  case a
  of faNone: return
  of faRedraw: discard
  of faChanged: w.apply()
  of faAdd: w.addTyped()
  of faClose:
    discard DestroyWindow(w.hwnd)
    return
  w.invalidate()

proc typedText(wParam: WPARAM): string =
  let cp = int(wParam)
  if cp < 32 or cp == 127 or cp in 0xD800 .. 0xDFFF: "" else: $Rune(cp)

proc pasteText(w: FeedsWindow) =
  ## Ctrl+V in the address line: the first line of the clipboard text.
  if not w.s.adding or OpenClipboard(w.hwnd) == 0: return
  let mem = GetClipboardData(CF_UNICODETEXT)
  if mem != 0:
    let p = GlobalLock(mem)
    if p != nil:
      let text = $cast[LPWSTR](p)
      for line in text.splitLines:
        w.s.typeText(line.strip)                  # an address never has a line break
        break
      discard GlobalUnlock(mem)
  discard CloseClipboard()

# ---- window -------------------------------------------------------------------------------------------------------

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  let w = inst
  if w == nil or w.canvas == nil: return DefWindowProcW(hwnd, msg, wParam, lParam)
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    discard BeginPaint(hwnd, addr ps)
    if w.canvas.ready: w.paint()
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_ERASEBKGND: return 1
  of WM_GETMINMAXINFO:
    let mm = cast[ptr MINMAXINFO](lParam)
    mm.ptMinTrackSize = POINT(x: LONG(640.0 * w.dpi / 96), y: LONG(260.0 * w.dpi / 96))
    return 0
  of WM_SIZE:
    if wParam != SIZE_MINIMIZED:
      var r: RECT
      discard GetClientRect(hwnd, addr r)
      w.canvas.resize(r.right.int, r.bottom.int, w.dpi)
      w.s.select(w.s.selected, w.hDip)
      w.invalidate()
    return 0
  of WmDpiChanged:
    w.dpi = float32(HIWORD(wParam))
    let r = cast[ptr RECT](lParam)
    discard SetWindowPos(hwnd, 0, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER or SWP_NOACTIVATE)
    return 0
  of WM_CHAR:
    if wParam == 0x16:                              # Ctrl+V
      w.pasteText()
      w.invalidate()
    elif w.s.adding:
      let t = typedText(wParam)
      if t.len > 0 and t.len == 1: w.act(w.s.onChar(t[0], 0, w.hDip))
      elif t.len > 1: w.s.typeText(t); w.invalidate()
      elif wParam == 8: w.act(w.s.onChar('\b', 0, w.hDip))
    elif wParam < 128:
      w.act(w.s.onChar(char(wParam), int64(GetTickCount64()), w.hDip))
    return 0
  of WM_KEYDOWN:
    w.act(w.s.onKey(int(wParam), w.hDip))
    return 0
  of WM_MOUSEWHEEL:
    let notches = GET_WHEEL_DELTA_WPARAM(wParam) div 120
    let vis = visibleRows(w.hDip)
    w.s.scroll = clamp(w.s.scroll - notches * 3, 0, max(0, w.s.rows.len - vis))
    w.invalidate()
    return 0
  of WM_LBUTTONDOWN, WM_LBUTTONDBLCLK:
    let x = float32(GET_X_LPARAM(lParam)) * 96'f32 / w.dpi
    let y = float32(GET_Y_LPARAM(lParam)) * 96'f32 / w.dpi
    let row = w.s.rowAt(y, w.hDip)
    if row >= 0:
      w.s.select(row, w.hDip)
      if x < 64 or msg == WM_LBUTTONDBLCLK:         # the check box column, or a double click
        w.act(w.s.onKey(feedsmodel.VkReturn, w.hDip))
      else:
        w.invalidate()
    return 0
  of WM_CLOSE:
    discard DestroyWindow(hwnd)
    return 0
  of WM_DESTROY:
    discard EnableWindow(w.owner, TRUE)              # before the activation goes back
    discard SetForegroundWindow(w.owner)
    let c = w.canvas
    inst = nil
    c.destroy()
    return 0
  else: discard
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc openFeedsWindow*(owner: HWND, userAgent: string, rows: seq[FeedRow], onChange: proc (rows: seq[FeedRow])) =
  ## Non-blocking and modal for `owner`. Raises GfxError if Direct2D is missing.
  if inst != nil:
    discard SetForegroundWindow(inst.hwnd)
    return
  let w = FeedsWindow(owner: owner, dpi: 96, userAgent: userAgent, onChange: onChange,
                      s: newFeedsState(cleanFeedRows(rows)), texts: defaultFeedTexts())
  w.texts.found = "added: {0}"
  let cls = newWideCString(ClassName)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.style = CS_DBLCLKS
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.lpszClassName = cls
  discard RegisterClassExW(addr wc)                   # fails harmlessly when it is registered already
  var ownerRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  let dpi = max(getDpiForWindow(owner), 96'u32).float32
  let ww = int32(1000.0 * dpi / 96)
  let wh = int32(520.0 * dpi / 96)
  let x = ownerRect.left + ((ownerRect.right - ownerRect.left) - ww) div 2
  let y = ownerRect.top + int32(60.0 * dpi / 96)
  inst = w
  w.hwnd = CreateWindowExW(0, cls, newWideCString("PaperRadar: Feeds"), WS_OVERLAPPEDWINDOW,
                           x, y, ww, wh, owner, 0, wc.hInstance, nil)
  if w.hwnd == 0:
    inst = nil
    raise newException(GfxError, "CreateWindowEx failed")
  titleBar(w.hwnd, paletteDark, pal.headBgCol, pal.textHiCol)
  w.dpi = max(getDpiForWindow(w.hwnd), 96'u32).float32
  w.dw = newDWrite()
  w.fonts = makeFonts(w.dw)
  var r: RECT
  discard GetClientRect(w.hwnd, addr r)
  w.canvas = newCanvas(cast[pointer](w.hwnd), r.right.int, r.bottom.int, w.dpi)
  discard EnableWindow(owner, FALSE)
  discard ShowWindow(w.hwnd, SW_SHOW)
  discard UpdateWindow(w.hwnd)
  discard SetForegroundWindow(w.hwnd)
