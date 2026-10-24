import std/unittest
import desk/model

const W = 1280'f32
const H = 800'f32

proc side(): seq[SideItem] =
  buildSidebar(@[(name: "Rust", fresh: 2), (name: "Fuzzing", fresh: 0)], @[(category: "cs.SE", count: 30), (category: "cs.PL", count: 5)], H)

suite "scrolling and cards":
  test "content height and clamping":
    var s = newDeskState()
    s.total = 100
    check contentHeight(100) == 100 * Pitch + CardGap
    s.scrollBy(1e9, W, H)
    check s.scrollY == s.maxScroll(W, H)
    s.scrollBy(-1e9, W, H)
    check s.scrollY == 0
    s.total = 2
    check s.maxScroll(W, H) == 0
  test "visible range follows the scroll position":
    var s = newDeskState()
    s.total = 1000
    let r0 = s.visibleRange(W, H)
    check r0.first == 0 and r0.last >= 5 and r0.last <= 8
    s.scrollBy(Pitch * 50, W, H)
    let r1 = s.visibleRange(W, H)
    check r1.first in 49 .. 50 and r1.last > r1.first
  test "ensureVisible and moveSelection":
    var s = newDeskState()
    s.total = 1000
    s.moveSelection(1, W, H)
    check s.selected == 0
    for _ in 1 .. 30: s.moveSelection(1, W, H)
    check s.selected == 30
    let c = s.cardRect(30, W, H)
    check c.y >= ToolbarH and c.y + c.h <= H - StatusH
    s.moveSelection(-99, W, H)
    check s.selected == 0 and s.scrollY == 0
  test "scrollbar thumb: none when everything fits, drag maps to scroll":
    var s = newDeskState()
    s.total = 2
    check s.thumbRect(W, H).h == 0
    s.total = 1000
    let th = s.thumbRect(W, H)
    check th.h >= 32 and th.y == trackRect(W, H).y
    s.dragGrab = 5
    s.scrollFromThumb(trackRect(W, H).y + trackRect(W, H).h, W, H)
    check s.scrollY == s.maxScroll(W, H)
    s.scrollFromThumb(-100, W, H)
    check s.scrollY == 0

suite "hit testing":
  test "toolbar":
    var s = newDeskState()
    let t = toolbarRects(W)
    check s.hitTest(t.pdf.x + 3, 20, W, H, side()).kind == hkChipPdf
    check s.hitTest(t.best.x + 3, 20, W, H, side()).kind == hkSortBest
    check s.hitTest(t.help.x + 3, 20, W, H, side()).kind == hkHelp
    check s.hitTest(t.feeds.x + 3, 20, W, H, side()).kind == hkFeeds
    check s.hitTest(t.search.x + 3, 20, W, H, side()).kind == hkSearch
    s.search = "x"
    check s.hitTest(t.clear.x + 3, 20, W, H, side()).kind == hkSearchClear
  test "toolbar chips do not overlap and fit a 1200 px window":
    let t = toolbarRects(1200)
    check t.search.x + t.search.w <= t.pdf.x
    check t.help.x + t.help.w <= 1200
  test "sidebar":
    var s = newDeskState()
    let sd = side()
    var topicRow, newRow, catRow: SideItem
    for it in sd:
      if it.kind == skTopic and it.idx == 1: topicRow = it
      if it.kind == skNewTopic: newRow = it
      if it.kind == skCat and it.idx == 0: catRow = it
    check newRow.y == topicRow.y + SideRowH and newRow.y + SideRowH <= catRow.y   # after the topics, before FACH
    check s.hitTest(20, newRow.y + 5, W, H, sd).kind == hkSideNewTopic
    check s.hitTest(20, topicRow.y + 5, W, H, sd) == Hit(kind: hkSideTopic, idx: 1)
    check s.hitTest(SidebarW - 20, topicRow.y + 5, W, H, sd) == Hit(kind: hkSideTopicDel, idx: 1)
    check s.hitTest(20, catRow.y + 5, W, H, sd).kind == hkSideCat
    check s.hitTest(20, ToolbarH + 5, W, H, sd).kind == hkNone          # the header
  test "cards and their buttons":
    var s = newDeskState()
    s.total = 50
    let c = s.cardRect(1, W, H)
    check s.hitTest(c.x + 300, c.y + 20, W, H, side()) == Hit(kind: hkCard, idx: 1)
    let b = cardButtons(c)
    check s.hitTest(b.open.x + 4, b.open.y + 4, W, H, side()) == Hit(kind: hkCardOpen, idx: 1)
    check s.hitTest(b.folder.x + 4, b.folder.y + 4, W, H, side()) == Hit(kind: hkCardFolder, idx: 1)
    check s.hitTest(b.details.x + 4, b.details.y + 4, W, H, side()) == Hit(kind: hkCardDetails, idx: 1)
    check s.hitTest(c.x + 300, c.y + c.h + 3, W, H, side()).kind == hkNone      # the gap between cards
  test "the details overlay covers the cards and the scrollbar":
    var s = newDeskState()
    s.total = 500
    let tr = trackRect(W, H)
    check s.hitTest(tr.x + 3, tr.y + 100, W, H, side()).kind == hkScrollbar
    s.detailOpen = true
    let p = detailsPanel(W, H)
    check s.hitTest(p.x + 40, p.y + 200, W, H, side()).kind == hkDetailBody
    let b = detailsButtons(p)
    check s.hitTest(b.close.x + 3, b.close.y + 3, W, H, side()).kind == hkDetailClose
    check s.hitTest(b.source.x + 3, b.source.y + 3, W, H, side()).kind == hkDetailSource
    check s.hitTest(SidebarW + 100, ToolbarH + 40, W, H, side()).kind == hkCard
  test "the theme row at the bottom of the sidebar":
    var s = newDeskState()
    let r = themeRect(H)
    check s.hitTest(20, r.y + 5, W, H, side()).kind == hkTheme
    check r.y + r.h <= H - StatusH
    for it in side(): check it.sideRect.y + it.sideRect.h <= r.y
  test "help covers everything":
    var s = newDeskState()
    s.helpOpen = true
    check s.hitTest(20, 100, W, H, side()).kind == hkOverlay
  test "every hit kind has a hint except none":
    for k in HitKind:
      if k != hkNone: check hintFor(k).len > 0

suite "search box":
  test "typing, caret, backspace, delete on multibyte text":
    var s = newDeskState()
    s.insertText("Größe")
    check s.search == "Größe" and s.caret == s.search.len
    check s.backspace() and s.search == "Größ"
    s.caretLeft()
    check s.caret == 4                               # G r ö(2 bytes) | ß(2 bytes)
    s.insertText("x")
    check s.search == "Gröxß" and s.caret == 5
    check s.deleteForward() and s.search == "Gröx"
    check not s.deleteForward()
    s.caretLeft(); s.caretLeft(); s.caretLeft(); s.caretLeft()
    check s.caret == 0 and not s.backspace()
    s.caretRight(); s.caretRight()
    check s.caret == 2
    check s.clearSearch() and s.search == "" and s.caret == 0
    check not s.clearSearch()
