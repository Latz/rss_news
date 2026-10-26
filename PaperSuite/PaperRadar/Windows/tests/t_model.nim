import std/unittest
import types, ui/gridmodel

const H = 24'f32 + 22'f32 + 10 * 20'f32      # exactly ten visible rows

suite "geometry":
  test "Ctrl+S in the search box keeps the filter and saves the topic":
    var state = newGridState(10)
    discard state.onChar('/', H)
    for character in "rust": discard state.typeText($character)
    check state.onChar('\x13', H) == gaSaveTopic and not state.searching and state.searchQuery == "rust"
  test "visible rows":
    check visibleRows(H) == 10
    check visibleRows(H + 19) == 10
    check visibleRows(1080) == 51
    check visibleRows(0) == 1
  test "rowAt":
    var state = newGridState(100)
    state.scrollOffset = 5
    check state.rowAt(0, H) == -1                    # header
    check state.rowAt(24, H) == 5
    check state.rowAt(24 + 20 * 3 + 1, H) == 8
    check state.rowAt(24 + 20 * 10, H) == -1         # status bar
    check newGridState(2).rowAt(24 + 20 * 5, H) == -1

suite "navigation":
  test "j/k clamp and scroll":
    var state = newGridState(30)
    for _ in 1 .. 12: check state.onChar('j', H) == gaRedraw
    check state.selectedRow == 12
    check state.scrollOffset == 3                    # row 12 is the last visible one
    for _ in 1 .. 50: discard state.onChar('k', H)
    check state.selectedRow == 0 and state.scrollOffset == 0
  test "g, G, paging, ctrl-d/u":
    var state = newGridState(100)
    discard state.onChar('G', H)
    check state.selectedRow == 99 and state.scrollOffset == 90
    discard state.onChar('g', H)
    check state.selectedRow == 0 and state.scrollOffset == 0
    discard state.onKey(VkNext, H)
    check state.selectedRow == 10
    discard state.onChar('\x15', H)
    check state.selectedRow == 5
    discard state.onKey(VkEnd, H)
    discard state.onKey(VkHome, H)
    check state.selectedRow == 0
  test "arrows":
    var state = newGridState(3)
    discard state.onKey(VkDown, H)
    discard state.onKey(VkDown, H)
    discard state.onKey(VkDown, H)
    check state.selectedRow == 2
    discard state.onKey(VkUp, H)
    check state.selectedRow == 1
  test "empty list":
    var state = newGridState(0)
    check state.selectedRow == -1
    discard state.onChar('j', H)
    check state.selectedRow == -1
  test "wheel scrolls without moving the selection":
    var state = newGridState(100)
    state.scrollBy(WheelRows, H)
    check state.scrollOffset == 3 and state.selectedRow == 0
    state.scrollBy(1000, H)
    check state.scrollOffset == 90
    state.scrollBy(-1000, H)
    check state.scrollOffset == 0
  test "actions":
    var state = newGridState(5)
    check state.onKey(VkReturn, H) == gaOpenPdf
    check state.onChar('v', H) == gaReveal
    check state.onChar('a', H) == gaToggleAbstract
    check state.onChar('q', H) == gaClose
    check state.onChar('z', H) == gaNone
  test "escape clears one thing at a time":
    var state = newGridState(5)
    state.inspectorOpen = true
    state.searchQuery = "rust"
    check state.onKey(VkEscape, H) == gaRedraw and not state.inspectorOpen and state.searchQuery == "rust"
    check state.onKey(VkEscape, H) == gaQueryChanged and state.searchQuery == ""
    check state.onKey(VkEscape, H) == gaNone
  test "category key":
    var state = newGridState(5)
    check state.onChar('c', H) == gaCycleCategory

suite "search box":
  test "slash opens it, letters go to the query instead of navigating":
    var state = newGridState(50)
    check state.onChar('/', H) == gaRedraw and state.searching
    check state.onChar('j', H) == gaQueryChanged
    check state.onChar('q', H) == gaQueryChanged            # q must not quit while typing
    check state.searchQuery == "jq" and state.selectedRow == 0
    check state.typeText("ü") == gaQueryChanged
    check state.searchQuery == "jqü"
  test "backspace removes whole UTF-8 characters":
    var state = newGridState(5)
    discard state.onChar('/', H)
    discard state.typeText("aü")
    check state.onChar('\b', H) == gaQueryChanged and state.searchQuery == "a"
    check state.onChar('\b', H) == gaQueryChanged and state.searchQuery == ""
    check state.onChar('\b', H) == gaNone
  test "enter keeps the filter, escape drops it":
    var state = newGridState(5)
    discard state.onChar('/', H)
    discard state.typeText("rust")
    check state.onKey(VkReturn, H) == gaRedraw and not state.searching and state.searchQuery == "rust"
    check state.onChar('j', H) == gaRedraw and state.selectedRow == 1      # navigation is back
    discard state.onChar('/', H)
    check state.onKey(VkEscape, H) == gaQueryChanged and not state.searching and state.searchQuery == ""
  test "arrows still move while typing; length is capped":
    var state = newGridState(5)
    discard state.onChar('/', H)
    check state.onKey(VkDown, H) == gaRedraw and state.selectedRow == 1
    for _ in 1 .. 300: discard state.onChar('x', H)
    check state.searchQuery.len == 100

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
      let cols = columns(w)
      check cols.score.r <= cols.date.l and cols.date.r <= cols.category.l and cols.category.r <= cols.id.l
      check cols.id.r <= cols.title.l and cols.title.r <= cols.authors.l and cols.authors.r <= cols.pdf.l
      check cols.pdf.r <= w
      check cols.title.r - cols.title.l >= 80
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
    var state = newGridState(5)
    check state.onChar('a', 1000) == gaToggleAbstract and state.inspectorOpen and not state.abstractFull
    check state.onChar('a', 1000) == gaToggleAbstract and state.abstractFull
    check state.onChar('a', 1000) == gaToggleAbstract and not state.abstractFull
    check state.onKey(VkEscape, 1000) == gaRedraw and not state.inspectorOpen
  test "a without a selection does nothing":
    var state = newGridState(0)
    check state.onChar('a', 1000) == gaNone and not state.inspectorOpen
  test "geometry: the grid gives the drawer room and keeps the selection visible":
    check inspectorHeight(500) == 190
    check inspectorHeight(2000) == 340
    check inspectorHeight(100) == 180
    var state = newGridState(100)
    check state.gridHeight(1000) == 1000
    state.selectRow(40, 1000)
    discard state.onChar('a', 1000)
    check state.gridHeight(1000) == 660
    check state.selectedRow >= state.scrollOffset and state.selectedRow < state.scrollOffset + visibleRows(state.gridHeight(1000))

suite "watch keys":
  test "s, w, x, m":
    var state = newGridState(5)
    check state.onChar('w', 1000) == gaCycleTopic
    check state.onChar('s', 1000) == gaSaveTopic
    check state.onChar('x', 1000) == gaRemoveTopic
    check state.onChar('m', 1000) == gaMarkSeen
  test "they are plain letters while typing a search":
    var state = newGridState(5)
    discard state.onChar('/', 1000)
    for character in "swxm": check state.onChar(character, 1000) == gaQueryChanged
    check state.searchQuery == "swxm"
  test "escape clears the topic filter together with the others":
    var state = newGridState(5)
    state.activeTopic = "Rust"
    check state.onKey(VkEscape, 1000) == gaQueryChanged and state.activeTopic == ""
    check state.onKey(VkEscape, 1000) == gaNone

import ui/helptext

suite "help":
  test "? opens it, any key closes it and does nothing else":
    var state = newGridState(5)
    check state.onChar('?', 1000) == gaRedraw and state.helpOpen
    check state.onChar('j', 1000) == gaRedraw and not state.helpOpen and state.selectedRow == 0    # j only closed the help
    discard state.onChar('?', 1000)
    check state.onKey(VkEscape, 1000) == gaRedraw and not state.helpOpen
    discard state.onChar('?', 1000)
    check state.onKey(VkDown, 1000) == gaRedraw and not state.helpOpen and state.selectedRow == 0
    discard state.onChar('?', 1000)
    check state.onChar('q', 1000) == gaRedraw                    # q closes the help, it does not quit
  test "a question mark typed into the search box is text":
    var state = newGridState(5)
    discard state.onChar('/', 1000)
    check state.onChar('?', 1000) == gaQueryChanged and state.searchQuery == "?" and not state.helpOpen
  test "every single key the help describes really does something":
    let keys = helpKeyChars()
    check keys.len >= 14
    for character in keys:
      var state = newGridState(5)
      check state.onChar(character, 1000) != gaNone
  test "named keys of the help work too":
    var state = newGridState(50)
    check state.onKey(VkReturn, 1000) == gaOpenPdf
    check state.onKey(VkNext, 1000) == gaRedraw and state.selectedRow > 0
    check state.onKey(VkPrior, 1000) == gaRedraw
  test "the help has content in both columns and every key row has text":
    check HelpLeft.len > 8 and HelpRight.len > 8
    for line in HelpLeft:
      check line.text.len > 0
    for line in HelpRight:
      check line.text.len > 0
      if line.kind == hkKey: check line.key.len > 0
