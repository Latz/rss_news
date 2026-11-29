## PaperRadar's feed manager window on Wayland: the twin of ../../Windows/src/ui/feedswin.nim (same look and keys:
## j/k, space, d d, a, q; same API) on a Qt window. Every change is handed to `onChange` at once.
import std/[monotimes, strutils, unicode]
import feedcore/[feedrules, fetcher]
import gfxqt/[com, d2d, dwrite]
import qtwin
import ui/[feedsmodel, grid_renderer]

type
  FeedsWindow = ref object
    hwnd: int
    owner: int
    canvas: Canvas
    dw: DWrite
    fonts: GridFonts
    s: FeedsState
    userAgent: string
    onChange: proc (rows: seq[FeedRow])
    texts: FeedTexts

  FeedCheck* = proc (url: string): tuple[status, title: string]

const
  CheckTimeoutSec = 10
  Hints = "j/k move   space on/off   d d delete   a add   q close"

var
  inst: FeedsWindow
  checkFeedHook*: FeedCheck      ## self test: answers without the network (nil = the real check)

proc feedsWindow*(): int =
  ## The open window, 0 if none (self test).
  if inst != nil: inst.hwnd else: 0

func hDip(w: FeedsWindow): float32 = w.canvas.heightDip

proc invalidate(w: FeedsWindow) = invalidate(w.hwnd)

proc apply(w: FeedsWindow) =
  if w.onChange != nil: w.onChange(cleanFeedRows(w.s.rows))

proc paint(w: FeedsWindow) =
  let canvas = w.canvas
  let fonts = w.fonts
  let state = w.s
  let width = canvas.widthDip
  let h = canvas.heightDip
  canvas.beginDraw()
  canvas.clear(rgb8(pal.bgCol))
  canvas.fillRect(rect(0, 0, width, HeaderH), rgb8(pal.headBgCol))
  canvas.fillRect(rect(0, HeaderH - 1, width, HeaderH), rgb8(pal.lineCol))
  const nameX = 64'f32
  let urlX = nameX + 220
  canvas.drawText("ON", fonts.head, rect(Pad, 0, nameX, HeaderH), rgb8(pal.amberCol))
  canvas.drawText("NAME", fonts.head, rect(nameX, 0, urlX, HeaderH), rgb8(pal.amberCol))
  canvas.drawText("ADDRESS", fonts.head, rect(urlX, 0, width, HeaderH), rgb8(pal.amberCol))
  let vis = visibleRows(h)
  for rowIndex in 0 ..< vis:
    let i = state.scroll + rowIndex
    if i >= state.rows.len: break
    let y = HeaderH + rowIndex.float32 * RowH
    let row = state.rows[i]
    if i == state.selected:
      canvas.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowSelCol))
      canvas.fillRect(rect(0, y, 3, y + RowH), rgb8(pal.amberCol))
    elif (i and 1) == 1:
      canvas.fillRect(rect(0, y, width, y + RowH), rgb8(pal.rowAltCol))
    canvas.drawText(if row.enabled: "[x]" else: "[ ]", fonts.left, rect(Pad, y, nameX, y + RowH),
               rgb8(if row.enabled: pal.greenCol else: pal.textLoCol))
    canvas.drawText(row.name, if row.enabled: fonts.bold else: fonts.left, rect(nameX, y, urlX - 8, y + RowH),
               rgb8(if row.enabled: pal.textHiCol else: pal.textLoCol), clip = true)
    canvas.drawText(row.url, fonts.left, rect(urlX, y, width - Pad, y + RowH), rgb8(if row.enabled: pal.textMidCol else: pal.textLoCol), clip = true)
  if state.rows.len == 0:
    canvas.drawText("No feeds: press a to add one by its address", fonts.left, rect(Pad, HeaderH + 8, width, HeaderH + 8 + RowH),
               rgb8(pal.textLoCol))
  if state.rows.len > vis:
    let trackH = vis.float32 * RowH
    let thumbH = max(16'f32, trackH * vis.float32 / state.rows.len.float32)
    let thumbT = HeaderH + (trackH - thumbH) * state.scroll.float32 / max(1, state.rows.len - vis).float32
    canvas.fillRect(rect(width - 4, thumbT, width, thumbT + thumbH), rgb8(pal.amberCol, 0.45))
  let sy = h - StatusH
  canvas.fillRect(rect(0, sy, width, h), rgb8(pal.headBgCol))
  canvas.fillRect(rect(0, sy, width, sy + 1), rgb8(pal.lineCol))
  let left = rect(Pad, sy, width - 120, h)
  if state.adding:
    canvas.drawText("add> " & state.input & "_", fonts.status, left, rgb8(pal.amberCol), clip = true)
  else:
    canvas.drawText(if state.status.len > 0: state.status else: Hints, fonts.status, left, rgb8(pal.textMidCol), clip = true)
  var on = 0
  for row in state.rows:
    if row.enabled: inc on
  canvas.drawText($on & "/" & $state.rows.len & " on", fonts.right, rect(width - 120, sy, width - Pad, h), rgb8(pal.amberCol))
  discard canvas.endDraw()

proc addTyped(w: FeedsWindow) =
  ## Enter in the address line: form and duplicate check, then the feed is fetched once to see that it is a feed.
  let url = w.s.input.strip
  if not w.s.addable(url):
    w.s.status = w.texts.invalidOrDuplicate
    return
  w.s.status = w.texts.checking
  repaintNow(w.hwnd)                              # the message is on screen while the request blocks
  let outcome = if checkFeedHook != nil: checkFeedHook(url)
                else: checkFeed(url, CheckTimeoutSec, w.userAgent, "")
  let problem = feedCheckMessage(outcome.status, w.texts)
  if problem.len > 0:
    w.s.status = problem
    return
  w.s.addFeedRow(url, outcome.title, w.hDip)
  w.s.status = w.texts.found.replace("{0}", w.s.rows[w.s.selected].name)
  w.apply()

proc act(w: FeedsWindow, action: FeedsAction) =
  case action
  of faNone: return
  of faRedraw: discard
  of faChanged: w.apply()
  of faAdd: w.addTyped()
  of faClose:
    closeWin(w.hwnd)
    return
  w.invalidate()

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000

proc onChar(w: FeedsWindow, code: int) =
  ## One typed character, as WM_CHAR on Windows.
  if code == 0x16:                                # Ctrl+V: the first line of the clipboard
    if w.s.adding:
      for line in clipboardText().splitLines:
        w.s.typeText(line.strip)
        break
    w.invalidate()
  elif w.s.adding:
    if code >= 32 and code != 127:
      let text = $Rune(code)
      if text.len == 1: w.act(w.s.onChar(text[0], 0, w.hDip))
      else:
        w.s.typeText(text)
        w.invalidate()
    elif code == 8: w.act(w.s.onChar('\b', 0, w.hDip))
  elif code < 128:
    w.act(w.s.onChar(char(code), nowMs(), w.hDip))

proc handle(w: FeedsWindow, event: WinEvent) =
  case event.kind
  of EvPaint:
    if w.canvas.ready: w.paint()
  of EvResize:
    w.canvas.resize(int(event.x), int(event.y), 96)
    w.s.select(w.s.selected, w.hDip)
    w.invalidate()
  of EvKey:
    if event.a != 0:
      w.act(w.s.onKey(event.a, w.hDip))
      if inst != w: return                        # the key closed the window
    for rune in event.text.runes: w.onChar(rune.int)   # as on Windows: WM_KEYDOWN, then WM_CHAR
  of EvWheel:
    let notches = int(event.y)
    let vis = visibleRows(w.hDip)
    w.s.scroll = clamp(w.s.scroll - notches * 3, 0, max(0, w.s.rows.len - vis))
    w.invalidate()
  of EvMouseDown, EvMouseDouble:
    let row = w.s.rowAt(event.y, w.hDip)
    if row >= 0:
      w.s.select(row, w.hDip)
      if event.x < 64 or event.kind == EvMouseDouble:   # the check box column, or a double click
        w.act(w.s.onKey(feedsmodel.VkReturn, w.hDip))
      else:
        w.invalidate()
  of EvClose:
    setWinEnabled(w.owner, true)                  # before the activation goes back
    activate(w.owner)
    inst = nil
    w.canvas.destroy()
    destroyWin(w.hwnd)
  else: discard

proc openFeedsWindow*(owner: int, userAgent: string, rows: seq[FeedRow], onChange: proc (rows: seq[FeedRow])) =
  ## Non-blocking and modal for `owner`.
  if inst != nil:
    activate(inst.hwnd)
    return
  let w = FeedsWindow(owner: owner, userAgent: userAgent, onChange: onChange,
                      s: newFeedsState(cleanFeedRows(rows)), texts: defaultFeedTexts())
  w.texts.found = "added: {0}"
  inst = w
  w.hwnd = createWin("PaperRadar: Feeds", 1000, 520, 640, 260, proc (event: WinEvent) = w.handle(event), owner)
  w.dw = newDWrite()
  w.fonts = makeFonts(w.dw)
  w.canvas = newCanvas(cast[pointer](w.hwnd), int(winWidth(w.hwnd)), int(winHeight(w.hwnd)), 96)
  setWinEnabled(owner, false)
  showWin(w.hwnd)

proc feedsKey*(virtualKey: int, text = "") =
  ## Self test: a key press in the feed window.
  if inst != nil: inst.handle(WinEvent(kind: EvKey, a: virtualKey, text: text))
