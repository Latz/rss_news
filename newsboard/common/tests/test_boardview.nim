## The shared board view drawn on a recording canvas: no window, no fonts, just the calls a backend receives.

import std/[times, strutils, tables, sequtils]
import unittest2
import model, i18n, config
import ui/boardview

type RecordingCanvas = object
  calls: seq[string]
  texts: seq[string]
  images: int

proc fillRect(c: var RecordingCanvas, l, t, r, b: float32, brush: Brush) = c.calls.add "fillRect"
proc fillRoundedRect(c: var RecordingCanvas, l, t, r, b, radius: float32, brush: Brush) = c.calls.add "fillRoundedRect"
proc strokeRoundedRect(c: var RecordingCanvas, l, t, r, b, radius: float32, brush: Brush) = c.calls.add "strokeRoundedRect"
proc fillEllipse(c: var RecordingCanvas, x, y, rx, ry: float32, brush: Brush) = c.calls.add "fillEllipse"
proc strokeEllipse(c: var RecordingCanvas, x, y, rx, ry: float32, brush: Brush, width: float32) = c.calls.add "strokeEllipse"
proc drawTextRaw(c: var RecordingCanvas, font: FontRole, text: string, box: Box, brush: Brush) = c.texts.add text
proc measureRaw(c: var RecordingCanvas, font: FontRole, text: string): float32 = text.len.float32 * 7
proc textHeightRaw(c: var RecordingCanvas, font: FontRole, text: string, width: float32): float32 =
  18 * (1 + int(text.len.float32 * 7 / max(width, 1))).float32
proc clearSurface(c: var RecordingCanvas, rgb: int, alpha: float32) = c.calls.add "clear"
proc pushOpacity(c: var RecordingCanvas, alpha: float32) = c.calls.add "pushOpacity"
proc popOpacity(c: var RecordingCanvas) = c.calls.add "popOpacity"
proc drawImage(c: var RecordingCanvas, key: string, image: DecodedImage, x, y, w, h, radius: float32, border: Brush): bool =
  inc c.images; true

initLanguages("en")

proc article(title, feed: string, score: int, ageMinutes: int): Headline =
  Headline(title: title, link: "https://example.org/" & title, feedUrl: feed, feedTitle: feed, aiDone: true, score: score,
           guid: title, publishedTime: getTime() - initDuration(minutes = ageMinutes), firstSeenTime: getTime())

proc freshBoard(): BoardState =
  var s: BoardState
  initBoard(s, 640, 520, false, 100)
  s.loaded = true
  s.board = @[article("Hero story", "Feed A", 9, 20), article("Second story", "Feed B", 6, 30),
              article("Third story", "Feed C", 5, 50)]
  s.onSize(640, 520)
  s

suite "board view":
  test "a frame draws the headlines and the status line":
    var s = freshBoard()
    var c: RecordingCanvas
    drawFrame(c, s)
    check c.calls[0] == "clear"
    check "Hero story" in c.texts
    check "Second story" in c.texts and "Third story" in c.texts
    check s.tabRects.len >= 1
  test "the skeleton is drawn until the first data arrives":
    var s = freshBoard()
    s.loaded = false
    s.board = @[]
    s.onSize(640, 520)
    var c: RecordingCanvas
    drawFrame(c, s)
    check "Newsboard" in c.texts and "Loading feeds…" in c.texts
  test "hit testing finds hero, rows, gear and close; clicks open the article":
    var s = freshBoard()
    var c: RecordingCanvas
    drawFrame(c, s)
    var opened: seq[string]
    s.openUrl = proc (url: string) = opened.add url
    let hero = s.regions.hero
    check s.hitTest(hero.x + 20, hero.y + 100).hero
    check s.hitTest(s.regions.gearBtn.x + 2, 10).gear
    check s.hitTest(s.regions.closeBtn.x + 2, 10).close
    let row = s.regions.rows[0]
    check s.hitTest(row.x + 20, row.y + row.h / 2).row == 0
    s.clickAt(row.x + 20, row.y + row.h / 2)
    check opened.len == 1 and opened[0].startsWith("https://example.org/")
    check s.articleAt(hero.x + 20, hero.y + 100) == s.view.hero
  test "hovering a row starts the tooltip timer, leaving it cancels":
    var s = freshBoard()
    var c: RecordingCanvas
    drawFrame(c, s)
    var timer: seq[bool]
    s.setTipTimer = proc (start: bool) = timer.add start
    let row = s.regions.rows[0]
    s.updateHover(row.x + 20, row.y + row.h / 2)
    check s.hoverRow == 0 and timer == @[false, true]
    s.showTip()
    check s.tipVisible
    s.updateHover(-1, -1)
    check s.hoverRow == -1 and not s.tipVisible
  test "the context menu offers feedback only for an article and checks 'always on top'":
    var s = freshBoard()
    s.alwaysOnTop = true
    let withArticle = s.menuEntries(0)
    let without = s.menuEntries(-1)
    check withArticle.len == without.len + 3
    check withArticle[0].command == mcSave
    var top: MenuEntry
    for entry in without:
      if not entry.separator and entry.command == mcToggleTop: top = entry
    check top.checked
  test "menu commands reach the callbacks":
    var s = freshBoard()
    var log: seq[string]
    s.onRefresh = proc () = log.add "refresh"
    s.onQuit = proc () = log.add "quit"
    s.onSignal = proc (headline: Headline, kind: SignalKind) = log.add headline.title & ":" & $kind
    s.runMenuCommand(mcRefresh, -1)
    s.runMenuCommand(mcQuit, -1)
    s.runMenuCommand(mcSave, 1)
    check log == @["refresh", "quit", "Second story:skSave"]
  test "drag zone: empty tab bar and status bar, not the buttons":
    var s = freshBoard()
    var c: RecordingCanvas
    drawFrame(c, s)
    check s.isDragZone(s.regions.status.x + 5, s.regions.status.y + 5)
    check not s.isDragZone(s.regions.gearBtn.x + 2, 10)

suite "view recompute during startup":
  test "held back while the startup sets its options, one recompute afterwards":
    var s = freshBoard()
    let heroBefore = s.board[s.view.hero].title
    recomputeHeld = true
    try:
      s.board.add(article("Brand new top story", "Feed D", 10, 1))
      recompute(s)
      check s.board[s.view.hero].title == heroBefore    # the view was not touched
    finally:
      recomputeHeld = false
    recompute(s)
    check s.board[s.view.hero].title == "Brand new top story"
    check not recomputeHeld

suite "tab fade":
  test "a tab switch starts the fade, the frame wraps hero and rows in an opacity layer":
    var s = freshBoard()
    var started = 0
    s.startFade = proc () = inc started
    var c: RecordingCanvas
    drawFrame(c, s)
    check "pushOpacity" notin c.calls and s.fadeAlpha() == 1   # no fade before the first switch
    s.openAuthor("Jane Doe")
    check started == 1 and s.fadeStart > 0
    c = RecordingCanvas()
    drawFrame(c, s)
    # crossfade: the previous content (fading out) and the new one (fading in), each in its own layer
    check c.calls.count("pushOpacity") == 2 and c.calls.count("popOpacity") == 2
    check "Hero story" in c.texts   # the old tab's hero is still drawn at the start of the fade
    check s.heroPill == Box() and s.view.hero < 0   # hit rectangles / view belong to the new tab
  test "fadeAlpha eases from the start alpha to 1 within TabFadeMs":
    var s = freshBoard()
    s.fadeStart = 1000
    check s.fadeAlpha(1000) == TabFadeStartAlpha
    let middle = s.fadeAlpha(1000 + TabFadeMs div 2)
    check middle > TabFadeStartAlpha and middle < 1
    check s.fadeAlpha(1000 + TabFadeMs) == 1
  test "new data and a changed tab list do not fade":
    gBoard = freshBoard()
    setCategories(@["Politik"])
    setBoard(gBoard.board)
    check gBoard.fadeStart == 0

suite "author pages":
  proc bylineBoard(): BoardState =
    var s = freshBoard()
    s.board[0].author = "Jane Doe and Ben Kurz"
    s.board[2].author = "Jane Doe"
    s.onSize(640, 520)
    s
  test "the hero shows the byline; a click on a name opens that author's page":
    var s = bylineBoard()
    var c: RecordingCanvas
    drawFrame(c, s)
    check s.authorTargets == @["Jane Doe", "Ben Kurz"]
    let name = s.authorRects[0]
    s.clickAt(name.x + 2, name.y + 5)
    check s.activeTab == authorTab("Jane Doe")
    check s.tabs[1] == authorTab("Jane Doe")
    var shown = s.view.rows
    shown.add(s.view.hero)
    check shown.len == 2 and 0 in shown and 2 in shown
  test "a click on the open author tab closes it, another tab removes it":
    var s = bylineBoard()
    s.openAuthor("Jane Doe")
    var c: RecordingCanvas
    drawFrame(c, s)
    let tab = s.tabRects[1]
    s.clickAt(tab.x + 2, tab.y + 5)
    check s.activeTab == AllTab and s.tabs.len == 1
    s.openAuthor("Jane Doe")
    s.openAuthor("Ben Kurz")
    check s.tabs.len == 2 and s.tabs[1] == authorTab("Ben Kurz")
  test "the context menu offers the byline's names, the menu command opens the page":
    var s = bylineBoard()
    let entries = s.menuEntries(0)
    check entries[2].command == mcAuthor1 and entries[2].label == "Articles by Jane Doe"
    check entries[3].command == mcAuthor2 and entries[3].label == "Articles by Ben Kurz"
    check s.menuEntries(1).len == s.menuEntries(-1).len + 3   # no byline, no entry
    s.runMenuCommand(mcAuthor2, 0)
    check s.activeTab == authorTab("Ben Kurz")
    check s.menuEntries(0).len == entries.len - 1   # the open page is not offered again
