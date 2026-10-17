import std/unittest
import types, ui/gridmodel

const H = 24'f32 + 22'f32 + 10 * 20'f32      # exactly ten visible rows

suite "geometry":
  test "Ctrl+S in the search box keeps the filter and saves the topic":
    var s = newGridState(10)
    discard s.onChar('/', H)
    for c in "rust": discard s.typeText($c)
    check s.onChar('\x13', H) == gaSaveTopic and not s.searching and s.searchQuery == "rust"
  test "visible rows":
    check visibleRows(H) == 10
    check visibleRows(H + 19) == 10
    check visibleRows(1080) == 51
    check visibleRows(0) == 1
  test "rowAt":
    var s = newGridState(100)
    s.scrollOffset = 5
    check s.rowAt(0, H) == -1                    # header
    check s.rowAt(24, H) == 5
    check s.rowAt(24 + 20 * 3 + 1, H) == 8
    check s.rowAt(24 + 20 * 10, H) == -1         # status bar
    check newGridState(2).rowAt(24 + 20 * 5, H) == -1

suite "navigation":
  test "j/k clamp and scroll":
    var s = newGridState(30)
    for _ in 1 .. 12: check s.onChar('j', H) == gaRedraw
    check s.selectedRow == 12
    check s.scrollOffset == 3                    # row 12 is the last visible one
    for _ in 1 .. 50: discard s.onChar('k', H)
    check s.selectedRow == 0 and s.scrollOffset == 0
  test "g, G, paging, ctrl-d/u":
    var s = newGridState(100)
    discard s.onChar('G', H)
    check s.selectedRow == 99 and s.scrollOffset == 90
    discard s.onChar('g', H)
    check s.selectedRow == 0 and s.scrollOffset == 0
    discard s.onKey(VkNext, H)
    check s.selectedRow == 10
    discard s.onChar('\x15', H)
    check s.selectedRow == 5
    discard s.onKey(VkEnd, H)
    discard s.onKey(VkHome, H)
    check s.selectedRow == 0
  test "arrows":
    var s = newGridState(3)
    discard s.onKey(VkDown, H)
    discard s.onKey(VkDown, H)
    discard s.onKey(VkDown, H)
    check s.selectedRow == 2
    discard s.onKey(VkUp, H)
    check s.selectedRow == 1
  test "empty list":
    var s = newGridState(0)
    check s.selectedRow == -1
    discard s.onChar('j', H)
    check s.selectedRow == -1
  test "wheel scrolls without moving the selection":
    var s = newGridState(100)
    s.scrollBy(WheelRows, H)
    check s.scrollOffset == 3 and s.selectedRow == 0
    s.scrollBy(1000, H)
    check s.scrollOffset == 90
    s.scrollBy(-1000, H)
    check s.scrollOffset == 0
  test "actions":
    var s = newGridState(5)
    check s.onKey(VkReturn, H) == gaOpenPdf
    check s.onChar('v', H) == gaReveal
    check s.onChar('a', H) == gaToggleAbstract
    check s.onChar('q', H) == gaClose
    check s.onChar('z', H) == gaNone
  test "escape clears one thing at a time":
    var s = newGridState(5)
    s.inspectorOpen = true
    s.searchQuery = "rust"
    check s.onKey(VkEscape, H) == gaRedraw and not s.inspectorOpen and s.searchQuery == "rust"
    check s.onKey(VkEscape, H) == gaQueryChanged and s.searchQuery == ""
    check s.onKey(VkEscape, H) == gaNone
  test "category key":
    var s = newGridState(5)
    check s.onChar('c', H) == gaCycleCategory

suite "search box":
  test "slash opens it, letters go to the query instead of navigating":
    var s = newGridState(50)
    check s.onChar('/', H) == gaRedraw and s.searching
    check s.onChar('j', H) == gaQueryChanged
    check s.onChar('q', H) == gaQueryChanged            # q must not quit while typing
    check s.searchQuery == "jq" and s.selectedRow == 0
    check s.typeText("ü") == gaQueryChanged
    check s.searchQuery == "jqü"
  test "backspace removes whole UTF-8 characters":
    var s = newGridState(5)
    discard s.onChar('/', H)
    discard s.typeText("aü")
    check s.onChar('\b', H) == gaQueryChanged and s.searchQuery == "a"
    check s.onChar('\b', H) == gaQueryChanged and s.searchQuery == ""
    check s.onChar('\b', H) == gaNone
  test "enter keeps the filter, escape drops it":
    var s = newGridState(5)
    discard s.onChar('/', H)
    discard s.typeText("rust")
    check s.onKey(VkReturn, H) == gaRedraw and not s.searching and s.searchQuery == "rust"
    check s.onChar('j', H) == gaRedraw and s.selectedRow == 1      # navigation is back
    discard s.onChar('/', H)
    check s.onKey(VkEscape, H) == gaQueryChanged and not s.searching and s.searchQuery == ""
  test "arrows still move while typing; length is capped":
    var s = newGridState(5)
    discard s.onChar('/', H)
    check s.onKey(VkDown, H) == gaRedraw and s.selectedRow == 1
    for _ in 1 .. 300: discard s.onChar('x', H)
    check s.searchQuery.len == 100

suite "windowing":
  test "covers":
    # window [100, 400) of 1000 rows, margin 60
    check windowCovers(100, 300, 1000, 200, 250, 60)
    check not windowCovers(100, 300, 1000, 150, 200, 60)      # too close to the left edge
    check not windowCovers(100, 300, 1000, 350, 395, 60)      # too close to the right edge
    check windowCovers(0, 300, 1000, 0, 50, 60)               # list start needs no spare rows on the left
    check windowCovers(700, 300, 1000, 940, 1000, 60)         # nor does the list end
    check windowCovers(0, 0, 0, 0, 0, 60)                     # empty list
  test "start centers the visible rows and stays inside the list":
    check windowStart(500, 40, 300, 1000) == 370
    check windowStart(0, 40, 300, 1000) == 0
    check windowStart(990, 40, 300, 1000) == 700
    check windowStart(5, 40, 300, 100) == 0

suite "layout and cells":
  test "columns do not overlap and fit":
    for w in [900'f32, 1280, 1920]:
      let c = columns(w)
      check c.score.r <= c.date.l and c.date.r <= c.category.l and c.category.r <= c.id.l
      check c.id.r <= c.title.l and c.title.r <= c.authors.l and c.authors.r <= c.pdf.l
      check c.pdf.r <= w
      check c.title.r - c.title.l >= 80
  test "formatting":
    check formatDate(0) == ""
    check formatDate(1_800_000_000) == "2027-01-15"
    check shortAuthors(@[]) == ""
    check shortAuthors(@["Jane Smith"]) == "Smith"
    check shortAuthors(@["Smith, Jane", "Bob Lee", "C D", "E F"]) == "Smith, Lee +2"
    check shortAuthors(@["Alan Wu (Microsoft Research)", "Lena Fischer"]) == "Wu, Fischer"
    check idLabel(PaperItem(arxivId: "2410.01234", doi: "10.1/x")) == "arXiv:2410.01234"
    check idLabel(PaperItem(doi: "10.1/x")) == "10.1/x"
    check pdfLabel(PaperItem(pdfUrl: "u")) == "pdf"
    check pdfLabel(PaperItem(pdfUrl: "u", isPdfDownloaded: true)) == "PDF"
    check firstCategory(PaperItem(category: "cs.SE cs.PL")) == "cs.SE"

suite "inspector":
  test "a opens on the gist, then toggles gist/abstract":
    var s = newGridState(5)
    check s.onChar('a', 1000) == gaToggleAbstract and s.inspectorOpen and not s.abstractFull
    check s.onChar('a', 1000) == gaToggleAbstract and s.abstractFull
    check s.onChar('a', 1000) == gaToggleAbstract and not s.abstractFull
    check s.onKey(VkEscape, 1000) == gaRedraw and not s.inspectorOpen
  test "a without a selection does nothing":
    var s = newGridState(0)
    check s.onChar('a', 1000) == gaNone and not s.inspectorOpen
  test "geometry: the grid gives the drawer room and keeps the selection visible":
    check inspectorHeight(500) == 190
    check inspectorHeight(2000) == 340
    check inspectorHeight(100) == 180
    var s = newGridState(100)
    check s.gridHeight(1000) == 1000
    s.selectRow(40, 1000)
    discard s.onChar('a', 1000)
    check s.gridHeight(1000) == 660
    check s.selectedRow >= s.scrollOffset and s.selectedRow < s.scrollOffset + visibleRows(s.gridHeight(1000))

suite "watch keys":
  test "s, w, x, m":
    var s = newGridState(5)
    check s.onChar('w', 1000) == gaCycleTopic
    check s.onChar('s', 1000) == gaSaveTopic
    check s.onChar('x', 1000) == gaRemoveTopic
    check s.onChar('m', 1000) == gaMarkSeen
  test "they are plain letters while typing a search":
    var s = newGridState(5)
    discard s.onChar('/', 1000)
    for c in "swxm": check s.onChar(c, 1000) == gaQueryChanged
    check s.searchQuery == "swxm"
  test "escape clears the topic filter together with the others":
    var s = newGridState(5)
    s.activeTopic = "Rust"
    check s.onKey(VkEscape, 1000) == gaQueryChanged and s.activeTopic == ""
    check s.onKey(VkEscape, 1000) == gaNone

import ui/helptext

suite "help":
  test "? opens it, any key closes it and does nothing else":
    var s = newGridState(5)
    check s.onChar('?', 1000) == gaRedraw and s.helpOpen
    check s.onChar('j', 1000) == gaRedraw and not s.helpOpen and s.selectedRow == 0    # j only closed the help
    discard s.onChar('?', 1000)
    check s.onKey(VkEscape, 1000) == gaRedraw and not s.helpOpen
    discard s.onChar('?', 1000)
    check s.onKey(VkDown, 1000) == gaRedraw and not s.helpOpen and s.selectedRow == 0
    discard s.onChar('?', 1000)
    check s.onChar('q', 1000) == gaRedraw                    # q closes the help, it does not quit
  test "a question mark typed into the search box is text":
    var s = newGridState(5)
    discard s.onChar('/', 1000)
    check s.onChar('?', 1000) == gaQueryChanged and s.searchQuery == "?" and not s.helpOpen
  test "every single key the help describes really does something":
    let keys = helpKeyChars()
    check keys.len >= 14
    for c in keys:
      var s = newGridState(5)
      check s.onChar(c, 1000) != gaNone
  test "named keys of the help work too":
    var s = newGridState(50)
    check s.onKey(VkReturn, 1000) == gaOpenPdf
    check s.onKey(VkNext, 1000) == gaRedraw and s.selectedRow > 0
    check s.onKey(VkPrior, 1000) == gaRedraw
  test "the help has content in both columns and every key row has text":
    check HelpLeft.len > 8 and HelpRight.len > 8
    for l in HelpLeft:
      check l.text.len > 0
    for l in HelpRight:
      check l.text.len > 0
      if l.kind == hkKey: check l.key.len > 0
