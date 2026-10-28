## The shared board view drawn on a recording canvas: no window, no fonts, just the calls a backend receives.

import std/[times, strutils, tables, sequtils]
import unittest2
import model, i18n, config
import ui/boardview

type RecordingCanvas = object
  calls: seq[string]
  texts: seq[string]
  alphas: seq[float32]   # the opacity of each pushOpacity layer, in call order
  images: int

proc fillRect(canvas: var RecordingCanvas, left, top, right, bottom: float32, brush: Brush) = canvas.calls.add "fillRect"
proc fillRoundedRect(canvas: var RecordingCanvas, left, top, right, bottom, radius: float32, brush: Brush) = canvas.calls.add "fillRoundedRect"
proc strokeRoundedRect(canvas: var RecordingCanvas, left, top, right, bottom, radius: float32, brush: Brush) = canvas.calls.add "strokeRoundedRect"
proc fillEllipse(canvas: var RecordingCanvas, x, y, radiusX, radiusY: float32, brush: Brush) = canvas.calls.add "fillEllipse"
proc strokeEllipse(canvas: var RecordingCanvas, x, y, radiusX, radiusY: float32, brush: Brush, width: float32) = canvas.calls.add "strokeEllipse"
proc drawTextRaw(canvas: var RecordingCanvas, font: FontRole, text: string, box: Box, brush: Brush) = canvas.texts.add text
proc measureRaw(canvas: var RecordingCanvas, font: FontRole, text: string): float32 = text.len.float32 * 7
proc textHeightRaw(canvas: var RecordingCanvas, font: FontRole, text: string, width: float32): float32 =
  18 * (1 + int(text.len.float32 * 7 / max(width, 1))).float32
proc clearSurface(canvas: var RecordingCanvas, rgb: int, alpha: float32) = canvas.calls.add "clear"
proc pushOpacity(canvas: var RecordingCanvas, alpha: float32) =
  canvas.calls.add "pushOpacity"; canvas.alphas.add alpha
proc popOpacity(canvas: var RecordingCanvas) = canvas.calls.add "popOpacity"
proc drawImage(canvas: var RecordingCanvas, key: string, image: DecodedImage, x, y, w, h, radius: float32, border: Brush): bool =
  inc canvas.images; true

initLanguages("en")

proc article(title, feed: string, score: int, ageMinutes: int): Headline =
  Headline(title: title, link: "https://example.org/" & title, feedUrl: feed, feedTitle: feed, aiDone: true, score: score,
           guid: title, publishedTime: getTime() - initDuration(minutes = ageMinutes), firstSeenTime: getTime())

proc freshBoard(): BoardState =
  var state: BoardState
  initBoard(state, 640, 520, false, 100)
  state.loaded = true
  state.board = @[article("Hero story", "Feed A", 9, 20), article("Second story", "Feed B", 6, 30),
              article("Third story", "Feed C", 5, 50)]
  state.onSize(640, 520)
  state

suite "board view":
  test "a frame draws the headlines and the status line":
    var state = freshBoard()
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check canvas.calls[0] == "clear"
    check "Hero story" in canvas.texts
    check "Second story" in canvas.texts and "Third story" in canvas.texts
    check state.tabRects.len >= 1
  test "the skeleton is drawn until the first data arrives":
    var state = freshBoard()
    state.loaded = false
    state.board = @[]
    state.onSize(640, 520)
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check "Newsboard" in canvas.texts and "Loading feeds…" in canvas.texts
  test "hit testing finds hero, rows, gear and close; clicks open the article":
    var state = freshBoard()
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    var opened: seq[string]
    state.openUrl = proc (url: string) = opened.add url
    let hero = state.regions.hero
    check state.hitTest(hero.x + 20, hero.y + 100).hero
    check state.hitTest(state.regions.gearBtn.x + 2, 10).gear
    check state.hitTest(state.regions.closeBtn.x + 2, 10).close
    check not state.hitTest(state.regions.trayBtn.x + 2, 10).tray   # no tray on this platform: no button
    var minimized = 0
    state.onTray = proc () = inc minimized
    check state.hitTest(state.regions.trayBtn.x + 2, 10).tray
    state.clickAt(state.regions.trayBtn.x + 2, 10)
    check minimized == 1
    let row = state.regions.rows[0]
    check state.hitTest(row.x + 20, row.y + row.h / 2).row == 0
    state.clickAt(row.x + 20, row.y + row.h / 2)
    check opened.len == 1 and opened[0].startsWith("https://example.org/")
    check state.articleAt(hero.x + 20, hero.y + 100) == state.view.hero
  test "hovering a row starts the tooltip timer, leaving it cancels":
    var state = freshBoard()
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    var timer: seq[bool]
    state.setTipTimer = proc (start: bool) = timer.add start
    let row = state.regions.rows[0]
    state.updateHover(row.x + 20, row.y + row.h / 2)
    check state.hoverRow == 0 and timer == @[false, true]
    state.showTip()
    check state.tipVisible
    state.updateHover(-1, -1)
    check state.hoverRow == -1 and not state.tipVisible
  test "the context menu offers feedback only for an article and checks 'always on top'":
    var state = freshBoard()
    state.alwaysOnTop = true
    let withArticle = state.menuEntries(0)
    let without = state.menuEntries(-1)
    check withArticle.len == without.len + 3
    check withArticle[0].command == mcSave
    var top: MenuEntry
    for entry in without:
      if not entry.separator and entry.command == mcToggleTop: top = entry
    check top.checked
  test "menu commands reach the callbacks":
    var state = freshBoard()
    var log: seq[string]
    state.onRefresh = proc () = log.add "refresh"
    state.onQuit = proc () = log.add "quit"
    state.onSignal = proc (headline: Headline, kind: SignalKind) = log.add headline.title & ":" & $kind
    state.runMenuCommand(mcRefresh, -1)
    state.runMenuCommand(mcQuit, -1)
    state.runMenuCommand(mcSave, 1)
    check log == @["refresh", "quit", "Second story:skSave"]
  test "drag zone: empty tab bar and status bar, not the buttons":
    var state = freshBoard()
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check state.isDragZone(state.regions.status.x + 5, state.regions.status.y + 5)
    check not state.isDragZone(state.regions.gearBtn.x + 2, 10)

suite "resize":
  test "a resize that keeps the row count only moves the boxes; a different count re-selects the rows":
    var state = freshBoard()
    let rows = state.view.rows
    let rowCountBefore = state.regions.rows.len
    state.onSize(700, 530)
    check state.view.rows == rows and state.regions.rows.len == rowCountBefore
    check state.regions.status.y == 530 - StatusH and state.regions.hero.w == 700 - 2 * Pad
    state.onSize(700, 1200)
    check state.regions.rows.len > rowCountBefore
    check state.view.rows.len == rows.len   # only three stories on the board: nothing more to show

suite "view recompute during startup":
  test "held back while the startup sets its options, one recompute afterwards":
    var state = freshBoard()
    let heroBefore = state.board[state.view.hero].title
    recomputeHeld = true
    try:
      state.board.add(article("Brand new top story", "Feed D", 10, 1))
      recompute(state)
      check state.board[state.view.hero].title == heroBefore    # the view was not touched
    finally:
      recomputeHeld = false
    recompute(state)
    check state.board[state.view.hero].title == "Brand new top story"
    check not recomputeHeld

suite "row insert":
  test "a new article slides the rows and fades itself in":
    gBoard = freshBoard()
    var started = 0
    gBoard.startRowAnim = proc () = inc started
    check gBoard.rowAnimStart == 0 and gBoard.rowAnimProgress() == 1
    setBoard(gBoard.board & article("Fresh story", "Feed D", 4, 1))
    check started == 1 and gBoard.rowAnimStart > 0
    check gBoard.rowFrom.len == gBoard.view.rows.len and -1 in gBoard.rowFrom
    var canvas: RecordingCanvas
    drawFrame(canvas, gBoard)
    check canvas.calls.count("pushOpacity") == 1 and canvas.calls.count("popOpacity") == 1   # only the new row is layered
    check "Fresh story" in canvas.texts
  test "the first data, a resize and an unchanged board do not animate":
    var state = freshBoard()
    check state.rowAnimStart == 0
    state.onSize(500, 480)
    check state.rowAnimStart == 0
    gBoard = freshBoard()
    setBoard(gBoard.board)
    check gBoard.rowAnimStart == 0 and gBoard.rowFrom.len == 0
  test "rowAnimProgress eases from 0 to 1 within RowSlideMs":
    var state = freshBoard()
    state.rowAnimStart = 1000
    check state.rowAnimProgress(1000) == 0
    let middle = state.rowAnimProgress(1000 + RowSlideMs div 2)
    check middle > 0 and middle < 1
    check state.rowAnimProgress(1000 + RowSlideMs) == 1

suite "tab fade":
  test "a tab switch starts the fade, the frame wraps hero and rows in an opacity layer":
    var state = freshBoard()
    var started = 0
    state.startFade = proc () = inc started
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check "pushOpacity" notin canvas.calls and state.fadeAlpha() == 1   # no fade before the first switch
    state.openAuthor("Jane Doe")
    check started == 1 and state.fadeStart > 0
    canvas = RecordingCanvas()
    drawFrame(canvas, state)
    # crossfade: the previous content (fading out) and the new one (fading in), each in its own layer
    check canvas.calls.count("pushOpacity") == 2 and canvas.calls.count("popOpacity") == 2
    check "Hero story" in canvas.texts   # the old tab's hero is still drawn at the start of the fade
    check state.heroPill == Box() and state.view.hero < 0   # hit rectangles / view belong to the new tab
  test "fadeAlpha eases from the start alpha to 1 within TabFadeMs":
    var state = freshBoard()
    state.fadeStart = 1000
    check state.fadeAlpha(1000) == TabFadeStartAlpha
    let middle = state.fadeAlpha(1000 + TabFadeMs div 2)
    check middle > TabFadeStartAlpha and middle < 1
    check state.fadeAlpha(1000 + TabFadeMs) == 1
  test "new data and a changed tab list do not fade":
    gBoard = freshBoard()
    setCategories(@["Politik"])
    setBoard(gBoard.board)
    check gBoard.fadeStart == 0
  test "fadeAlpha stays within 0..1, never decreases and is exactly 1 outside the fade":
    var state = freshBoard()
    check state.fadeAlpha(123456) == 1                      # no fade started
    state.fadeStart = 5000
    var previous = -1'f32
    for elapsed in countup(0, TabFadeMs + 50, 8):
      let alpha = state.fadeAlpha(5000 + elapsed)
      check alpha >= 0 and alpha <= 1 and alpha >= previous
      previous = alpha
    check state.fadeAlpha(4000) >= 0                          # a clock reading before the start does not go negative
    check state.fadeAlpha(5000 + TabFadeMs - 1) < 1 and state.fadeAlpha(5000 + TabFadeMs + 1) == 1
  test "the two layers of the crossfade add up to full opacity":
    var state = freshBoard()
    state.openAuthor("Jane Doe")
    state.fadeStart = nowTicks() - TabFadeMs div 2           # half way
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check canvas.alphas.len == 2
    check canvas.alphas[0] > 0 and canvas.alphas[0] < 1 and abs(canvas.alphas[0] + canvas.alphas[1] - 1) < 0.01'f32   # old fades out, new in
    check canvas.calls.find("pushOpacity") < canvas.calls.find("popOpacity")   # each layer is closed again
  test "the old content is drawn first, the new one on top, both with their own texts":
    var state = freshBoard()
    state.board[1].author = "Ben Kurz"
    state.onSize(640, 520)
    state.openAuthor("Ben Kurz")                              # the author page shows only "Second story"
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check "Hero story" in canvas.texts and "Second story" in canvas.texts
    check canvas.texts.find("Hero story") < canvas.texts.find("Second story")
    check state.board[state.view.hero].title == "Second story"   # the swap of the old view is undone after the frame
  test "after the fade only the new content is drawn, without any layer":
    var state = freshBoard()
    state.board[1].author = "Ben Kurz"
    state.onSize(640, 520)
    state.openAuthor("Ben Kurz")
    state.fadeStart = nowTicks() - TabFadeMs - 10
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check "pushOpacity" notin canvas.calls and "Hero story" notin canvas.texts and "Second story" in canvas.texts
  test "a switch away from an empty view fades in only (no layer for the old content)":
    var state = freshBoard()
    state.board = @[]
    state.onSize(640, 520)
    state.openAuthor("Jane Doe")
    check not state.fadeOldValid
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check canvas.calls.count("pushOpacity") == 1 and canvas.alphas[0] < 1
  test "a second switch during the fade restarts it from the page that was just shown":
    var state = freshBoard()
    state.board[1].author = "Ben Kurz"
    state.onSize(640, 520)
    var started = 0
    state.startFade = proc () = inc started
    state.openAuthor("Jane Doe")
    state.openAuthor("Ben Kurz")
    check started == 2 and state.fadeOldValid == false      # "Jane Doe" has no articles: nothing to fade out
    state.openAuthor("Jane Doe")
    check state.fadeOldValid                                  # leaving the Ben Kurz page: his hero fades out
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check "Second story" in canvas.texts
  test "new data or a resize during the fade cancels it (the old indices may not fit the board)":
    var state = freshBoard()
    state.openAuthor("Jane Doe")
    check state.fadeStart > 0 and state.fadeOldValid
    state.onSize(700, 540)
    check state.fadeStart == 0 and not state.fadeOldValid and state.fadeAlpha() == 1
    state.openAuthor("Ben Kurz")
    state.board.setLen(1)                                     # the board shrinks below the old view's indices
    recompute(state)
    var canvas: RecordingCanvas
    drawFrame(canvas, state)                                       # must not index past the board
    check "pushOpacity" notin canvas.calls
  test "the hit rectangles belong to the new content during the crossfade":
    var state = freshBoard()
    state.board[0].author = "Jane Doe"
    state.onSize(640, 520)
    state.openAuthor("Ben Kurz")                              # old hero has an author byline, the new page is empty
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check state.authorRects.len == 0 and state.sourceRects.len == 0 and state.heroPill == Box()

suite "window opacity":
  setup:
    gBoard = freshBoard()
  test "Ctrl + wheel steps by OpacityStep per notch, up = more opaque":
    var reported: seq[int]
    gBoard.onOpacity = proc (percent: int) = reported.add percent
    gBoard.opacityPct = 70
    stepOpacity(gBoard, 1)
    check gBoard.opacityPct == 70 + OpacityStep and reported == @[70 + OpacityStep]
    stepOpacity(gBoard, -3)
    check gBoard.opacityPct == 70 + OpacityStep - 3 * OpacityStep and reported.len == 2
  test "the palette follows the opacity (live), clamped to MinWindowOpacity..100":
    gBoard.opacityPct = 60
    stepOpacity(gBoard, -100)
    check gBoard.opacityPct == MinWindowOpacity and gBoard.palette.tintAlpha == MinWindowOpacity.float32 / 100
    stepOpacity(gBoard, 100)
    check gBoard.opacityPct == 100 and gBoard.palette.tintAlpha == 1.0'f32
  test "a step that changes nothing is not reported (no settings write)":
    var reported = 0
    gBoard.onOpacity = proc (percent: int) = inc reported
    gBoard.opacityPct = 100
    stepOpacity(gBoard, 1)
    check reported == 0 and gBoard.opacityPct == 100
    gBoard.opacityPct = MinWindowOpacity
    stepOpacity(gBoard, -1)
    check reported == 0 and gBoard.opacityPct == MinWindowOpacity
  test "without a callback the step still works":
    gBoard.onOpacity = nil
    gBoard.opacityPct = 50
    stepOpacity(gBoard, 2)
    check gBoard.opacityPct == 50 + 2 * OpacityStep
  test "setWindowOpacity clamps and rebuilds the palette":
    setWindowOpacity(1)
    check gBoard.opacityPct == MinWindowOpacity
    setWindowOpacity(250)
    check gBoard.opacityPct == 100 and gBoard.palette.tintAlpha == 1.0'f32

suite "author pages":
  proc bylineBoard(): BoardState =
    var s = freshBoard()
    s.board[0].author = "Jane Doe and Ben Kurz"
    s.board[2].author = "Jane Doe"
    s.onSize(640, 520)
    s
  test "the hero shows the byline; a click on a name opens that author's page":
    var state = bylineBoard()
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check state.authorTargets == @["Jane Doe", "Ben Kurz"]
    let name = state.authorRects[0]
    state.clickAt(name.x + 2, name.y + 5)
    check state.activeTab == authorTab("Jane Doe")
    check state.tabs[1] == authorTab("Jane Doe")
    var shown = state.view.rows
    shown.add(state.view.hero)
    check shown.len == 2 and 0 in shown and 2 in shown
  test "a click on the open author tab closes it, another tab removes it":
    var state = bylineBoard()
    state.openAuthor("Jane Doe")
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    let tab = state.tabRects[1]
    state.clickAt(tab.x + 2, tab.y + 5)
    check state.activeTab == AllTab and state.tabs.len == 1
    state.openAuthor("Jane Doe")
    state.openAuthor("Ben Kurz")
    check state.tabs.len == 2 and state.tabs[1] == authorTab("Ben Kurz")
  test "the context menu offers the byline's names, the menu command opens the page":
    var state = bylineBoard()
    let entries = state.menuEntries(0)
    check entries[2].command == mcAuthor1 and entries[2].label == "Articles by Jane Doe"
    check entries[3].command == mcAuthor2 and entries[3].label == "Articles by Ben Kurz"
    check state.menuEntries(1).len == state.menuEntries(-1).len + 3   # no byline, no entry
    state.runMenuCommand(mcAuthor2, 0)
    check state.activeTab == authorTab("Ben Kurz")
    check state.menuEntries(0).len == entries.len - 1   # the open page is not offered again

suite "robustness":
  test "any window size, also degenerate ones, draws and hit-tests without crashing":
    for (width, height) in [(0'i32, 0'i32), (1, 1), (-5, -5), (100, 20), (640, 0), (0, 640), (20000, 20000), (64, 20000)]:
      var state = freshBoard()
      state.onSize(width, height)
      var canvas: RecordingCanvas
      drawFrame(canvas, state)
      state.updateHover(width.float32 / 2, height.float32 / 2)
      state.updateHover(-1000, 1e9)
      check state.regions.rows.len <= 30
  test "an empty board, and a board of odd articles, draw":
    var state = freshBoard()
    state.board = @[]
    state.onSize(640, 600); recompute(state)
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    state.board = @[article("", "", 0, 0), article("x".repeat(5000), "f", 99, 100000), article("Ünïcödé 日本語 🙂", "f", -3, -10),
                    Headline(), Headline(title: "\x00\x01 ctl", link: "", feedUrl: "")]
    recompute(state)
    var again: RecordingCanvas
    drawFrame(again, state)
    state.clickAt(10, 10); state.clickAt(-1, -1); state.clickAt(1e9, 1e9)
    check true
  test "many articles: a 1000-story board is selected and drawn":
    proc word(n: int): string =   # distinct made-up words: similar titles would count as one event and be folded away
      var rest = n + 1000
      while rest > 0: result.add char(ord('a') + rest mod 26); rest = rest div 26
    var state = freshBoard()
    state.board = (0 ..< 1000).mapIt(article(word(it) & " " & word(it * 7 + 3) & " " & word(it * 13 + 5) & " " & word(it * 31 + 11), "Feed " & $(it mod 11), it mod 11, it mod 2000))
    state.onSize(640, 1500)
    var canvas: RecordingCanvas
    drawFrame(canvas, state)
    check state.view.rows.len == state.regions.rows.len
