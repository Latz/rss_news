import std/[strutils, unittest]
import feedcore/feedrules
import ui/feedsmodel

const H = 24'f32 + 22'f32 + 5 * 20'f32       # five visible rows

func rows(n: int): seq[FeedRow] =
  for i in 1 .. n: result.add FeedRow(url: "https://x" & $i & ".org/rss", name: "Feed " & $i, enabled: true)

suite "feed manager":
  test "navigation keeps the selection visible":
    var s = newFeedsState(rows(12))
    check s.selected == 0 and visibleRows(H) == 5
    for _ in 1 .. 7: discard s.onChar('j', 0, H)
    check s.selected == 7 and s.scroll == 3
    discard s.onChar('G', 0, H)
    check s.selected == 11 and s.scroll == 7
    discard s.onChar('g', 0, H)
    check s.selected == 0 and s.scroll == 0
    check s.onKey(VkNext, H) == faRedraw and s.selected == 5
    discard s.onKey(VkEnd, H)
    check s.selected == 11
  test "space and Enter switch a feed on or off":
    var s = newFeedsState(rows(3))
    check s.onChar(' ', 0, H) == faChanged and not s.rows[0].enabled
    check s.onKey(VkReturn, H) == faChanged and s.rows[0].enabled
  test "delete needs a second d within 5 s":
    var s = newFeedsState(rows(3))
    discard s.onChar('j', 0, H)
    check s.onChar('d', 1000, H) == faRedraw and s.rows.len == 3
    check s.onChar('d', 7000, H) == faRedraw and s.rows.len == 3      # too late: asks again
    check s.onChar('d', 8000, H) == faChanged and s.rows.len == 2
    check s.rows[1].name == "Feed 3" and s.selected == 1
    discard s.onChar('d', 9000, H)
    check s.onChar('d', 9100, H) == faChanged and s.rows.len == 1 and s.selected == 0
  test "delete of the last row leaves an empty list":
    var s = newFeedsState(rows(1))
    discard s.onChar('d', 0, H)
    check s.onChar('d', 10, H) == faChanged and s.rows.len == 0 and s.selected == -1
    check s.onChar(' ', 0, H) == faNone
  test "adding: typing, Backspace, Enter, Esc":
    var s = newFeedsState(rows(2))
    check s.onChar('a', 0, H) == faRedraw and s.adding
    for c in "https://new.org/rss": discard s.onChar(c, 0, H)
    discard s.onChar('x', 0, H)
    discard s.onChar('\b', 0, H)
    check s.input == "https://new.org/rss"
    discard s.onChar('j', 0, H)                       # letters are text now, not commands
    check s.input.endsWith("j") and s.selected == 0
    discard s.onChar('\b', 0, H)
    check s.onKey(VkReturn, H) == faAdd
    check s.addable(s.input)
    s.addFeedRow(s.input, "  New   Feed ", H)
    check s.rows.len == 3 and s.rows[2].name == "New Feed" and s.selected == 2 and not s.adding and s.input == ""
    check not s.addable("https://new.org/rss/")        # duplicate (trailing slash)
    check not s.addable("ftp://x.org")
    discard s.onChar('a', 0, H)
    check s.onKey(VkEscape, H) == faRedraw and not s.adding
    discard s.onChar('a', 0, H)
    check s.onKey(VkReturn, H) == faRedraw and not s.adding     # empty address: leaves the line
  test "Esc and q close, rowAt maps y":
    var s = newFeedsState(rows(4))
    check s.onKey(VkEscape, H) == faClose and s.onChar('q', 0, H) == faClose
    check s.rowAt(HeaderH + 5, H) == 0 and s.rowAt(HeaderH + RowH * 2 + 1, H) == 2
    check s.rowAt(3, H) == -1 and s.rowAt(H, H) == -1 and s.rowAt(HeaderH + RowH * 4 + 1, H) == -1
