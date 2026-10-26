import std/unittest
import desk/model

const W = 1280'f32
const H = 800'f32

proc side(): seq[SideItem] =
  buildSidebar(@[(name: "Rust", fresh: 2), (name: "Fuzzing", fresh: 0)], @[(category: "cs.SE", count: 30), (category: "cs.PL", count: 5)], H)

suite "scrolling and cards":
  test "content height and clamping":
    var state = newDeskState()
    state.total = 100
    check contentHeight(100) == 100 * Pitch + CardGap
    state.scrollBy(1e9, W, H)
    check state.scrollY == state.maxScroll(W, H)
    state.scrollBy(-1e9, W, H)
    check state.scrollY == 0
    state.total = 2
    check state.maxScroll(W, H) == 0
  test "visible range follows the scroll position":
    var state = newDeskState()
    state.total = 1000
    let r0 = state.visibleRange(W, H)
    check r0.first == 0 and r0.last >= 5 and r0.last <= 8
    state.scrollBy(Pitch * 50, W, H)
    let r1 = state.visibleRange(W, H)
    check r1.first in 49 .. 50 and r1.last > r1.first
  test "ensureVisible and moveSelection":
    var state = newDeskState()
    state.total = 1000
    state.moveSelection(1, W, H)
    check state.selected == 0
    for _ in 1 .. 30: state.moveSelection(1, W, H)
    check state.selected == 30
    let card = state.cardRect(30, W, H)
    check card.y >= ToolbarH and card.y + card.h <= H - StatusH
    state.moveSelection(-99, W, H)
    check state.selected == 0 and state.scrollY == 0
  test "scrollbar thumb: none when everything fits, drag maps to scroll":
    var state = newDeskState()
    state.total = 2
    check state.thumbRect(W, H).h == 0
    state.total = 1000
    let thumb = state.thumbRect(W, H)
    check thumb.h >= 32 and thumb.y == trackRect(W, H).y
    state.dragGrab = 5
    state.scrollFromThumb(trackRect(W, H).y + trackRect(W, H).h, W, H)
    check state.scrollY == state.maxScroll(W, H)
    state.scrollFromThumb(-100, W, H)
    check state.scrollY == 0

suite "hit testing":
  test "toolbar":
    var state = newDeskState()
    let toolbar = toolbarRects(W)
    check state.hitTest(toolbar.pdf.x + 3, 20, W, H, side()).kind == hkChipPdf
    check state.hitTest(toolbar.best.x + 3, 20, W, H, side()).kind == hkSortBest
    check state.hitTest(toolbar.help.x + 3, 20, W, H, side()).kind == hkHelp
    check state.hitTest(toolbar.feeds.x + 3, 20, W, H, side()).kind == hkFeeds
    check state.hitTest(toolbar.search.x + 3, 20, W, H, side()).kind == hkSearch
    state.search = "x"
    check state.hitTest(toolbar.clear.x + 3, 20, W, H, side()).kind == hkSearchClear
  test "toolbar chips do not overlap and fit a 1200 px window":
    let toolbar = toolbarRects(1200)
    check toolbar.search.x + toolbar.search.w <= toolbar.pdf.x
    check toolbar.help.x + toolbar.help.w <= 1200
  test "sidebar":
    var state = newDeskState()
    let sideItems = side()
    var topicRow, newRow, catRow: SideItem
    for item in sideItems:
      if item.kind == skTopic and item.idx == 1: topicRow = item
      if item.kind == skNewTopic: newRow = item
      if item.kind == skCat and item.idx == 0: catRow = item
    check newRow.y == topicRow.y + SideRowH and newRow.y + SideRowH <= catRow.y   # after the topics, before FACH
    check state.hitTest(20, newRow.y + 5, W, H, sideItems).kind == hkSideNewTopic
    check state.hitTest(20, topicRow.y + 5, W, H, sideItems) == Hit(kind: hkSideTopic, idx: 1)
    check state.hitTest(SidebarW - 20, topicRow.y + 5, W, H, sideItems) == Hit(kind: hkSideTopicDel, idx: 1)
    check state.hitTest(20, catRow.y + 5, W, H, sideItems).kind == hkSideCat
    check state.hitTest(20, ToolbarH + 5, W, H, sideItems).kind == hkNone          # the header
  test "cards and their buttons":
    var state = newDeskState()
    state.total = 50
    let card = state.cardRect(1, W, H)
    check state.hitTest(card.x + 300, card.y + 20, W, H, side()) == Hit(kind: hkCard, idx: 1)
    let buttons = cardButtons(card)
    check state.hitTest(buttons.open.x + 4, buttons.open.y + 4, W, H, side()) == Hit(kind: hkCardOpen, idx: 1)
    check state.hitTest(buttons.folder.x + 4, buttons.folder.y + 4, W, H, side()) == Hit(kind: hkCardFolder, idx: 1)
    check state.hitTest(buttons.details.x + 4, buttons.details.y + 4, W, H, side()) == Hit(kind: hkCardDetails, idx: 1)
    check state.hitTest(card.x + 300, card.y + card.h + 3, W, H, side()).kind == hkNone      # the gap between cards
  test "the details overlay covers the cards and the scrollbar":
    var state = newDeskState()
    state.total = 500
    let track = trackRect(W, H)
    check state.hitTest(track.x + 3, track.y + 100, W, H, side()).kind == hkScrollbar
    state.detailOpen = true
    let panel = detailsPanel(W, H)
    check state.hitTest(panel.x + 40, panel.y + 200, W, H, side()).kind == hkDetailBody
    let buttons = detailsButtons(panel)
    check state.hitTest(buttons.close.x + 3, buttons.close.y + 3, W, H, side()).kind == hkDetailClose
    check state.hitTest(buttons.source.x + 3, buttons.source.y + 3, W, H, side()).kind == hkDetailSource
    check state.hitTest(SidebarW + 100, ToolbarH + 40, W, H, side()).kind == hkCard
  test "the theme row at the bottom of the sidebar":
    var state = newDeskState()
    let rect = themeRect(H)
    check state.hitTest(20, rect.y + 5, W, H, side()).kind == hkTheme
    check rect.y + rect.h <= H - StatusH
    for item in side(): check item.sideRect.y + item.sideRect.h <= rect.y
  test "help covers everything":
    var state = newDeskState()
    state.helpOpen = true
    check state.hitTest(20, 100, W, H, side()).kind == hkOverlay
  test "every hit kind has a hint except none":
    for k in HitKind:
      if k != hkNone: check hintFor(k).len > 0

suite "search box":
  test "typing, caret, backspace, delete on multibyte text":
    var state = newDeskState()
    state.insertText("Größe")
    check state.search == "Größe" and state.caret == state.search.len
    check state.backspace() and state.search == "Größ"
    state.caretLeft()
    check state.caret == 4                               # G r ö(2 bytes) | ß(2 bytes)
    state.insertText("x")
    check state.search == "Gröxß" and state.caret == 5
    check state.deleteForward() and state.search == "Gröx"
    check not state.deleteForward()
    state.caretLeft(); state.caretLeft(); state.caretLeft(); state.caretLeft()
    check state.caret == 0 and not state.backspace()
    state.caretRight(); state.caretRight()
    check state.caret == 2
    check state.clearSearch() and state.search == "" and state.caret == 0
    check not state.clearSearch()
