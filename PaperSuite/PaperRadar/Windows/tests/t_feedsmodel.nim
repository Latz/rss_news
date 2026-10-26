import std/[strutils, unittest]
import feedcore/feedrules
import ui/feedsmodel

const H = 24'f32 + 22'f32 + 5 * 20'f32       # five visible rows

func rows(n: int): seq[FeedRow] =
  for i in 1 .. n: result.add FeedRow(url: "https://x" & $i & ".org/rss", name: "Feed " & $i, enabled: true)

suite "feed manager":
  test "navigation keeps the selection visible":
    var state = newFeedsState(rows(12))
    check state.selected == 0 and visibleRows(H) == 5
    for _ in 1 .. 7: discard state.onChar('j', 0, H)
    check state.selected == 7 and state.scroll == 3
    discard state.onChar('G', 0, H)
    check state.selected == 11 and state.scroll == 7
    discard state.onChar('g', 0, H)
    check state.selected == 0 and state.scroll == 0
    check state.onKey(VkNext, H) == faRedraw and state.selected == 5
    discard state.onKey(VkEnd, H)
    check state.selected == 11
  test "space and Enter switch a feed on or off":
    var state = newFeedsState(rows(3))
    check state.onChar(' ', 0, H) == faChanged and not state.rows[0].enabled
    check state.onKey(VkReturn, H) == faChanged and state.rows[0].enabled
  test "delete needs a second d within 5 s":
    var state = newFeedsState(rows(3))
    discard state.onChar('j', 0, H)
    check state.onChar('d', 1000, H) == faRedraw and state.rows.len == 3
    check state.onChar('d', 7000, H) == faRedraw and state.rows.len == 3      # too late: asks again
    check state.onChar('d', 8000, H) == faChanged and state.rows.len == 2
    check state.rows[1].name == "Feed 3" and state.selected == 1
    discard state.onChar('d', 9000, H)
    check state.onChar('d', 9100, H) == faChanged and state.rows.len == 1 and state.selected == 0
  test "delete of the last row leaves an empty list":
    var state = newFeedsState(rows(1))
    discard state.onChar('d', 0, H)
    check state.onChar('d', 10, H) == faChanged and state.rows.len == 0 and state.selected == -1
    check state.onChar(' ', 0, H) == faNone
  test "adding: typing, Backspace, Enter, Esc":
    var state = newFeedsState(rows(2))
    check state.onChar('a', 0, H) == faRedraw and state.adding
    for character in "https://new.org/rss": discard state.onChar(character, 0, H)
    discard state.onChar('x', 0, H)
    discard state.onChar('\b', 0, H)
    check state.input == "https://new.org/rss"
    discard state.onChar('j', 0, H)                       # letters are text now, not commands
    check state.input.endsWith("j") and state.selected == 0
    discard state.onChar('\b', 0, H)
    check state.onKey(VkReturn, H) == faAdd
    check state.addable(state.input)
    state.addFeedRow(state.input, "  New   Feed ", H)
    check state.rows.len == 3 and state.rows[2].name == "New Feed" and state.selected == 2 and not state.adding and state.input == ""
    check not state.addable("https://new.org/rss/")        # duplicate (trailing slash)
    check not state.addable("ftp://x.org")
    discard state.onChar('a', 0, H)
    check state.onKey(VkEscape, H) == faRedraw and not state.adding
    discard state.onChar('a', 0, H)
    check state.onKey(VkReturn, H) == faRedraw and not state.adding     # empty address: leaves the line
  test "Esc and q close, rowAt maps y":
    var state = newFeedsState(rows(4))
    check state.onKey(VkEscape, H) == faClose and state.onChar('q', 0, H) == faClose
    check state.rowAt(HeaderH + 5, H) == 0 and state.rowAt(HeaderH + RowH * 2 + 1, H) == 2
    check state.rowAt(3, H) == -1 and state.rowAt(H, H) == -1 and state.rowAt(HeaderH + RowH * 4 + 1, H) == -1
