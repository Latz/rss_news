## Draws the button bars of mouse mode, and finds the button under the mouse. Like the toolbars of other Windows readers:
## program-wide actions above, below each pane its own.
##
## Input:  the window's width and where the panes end; a mouse position (buttonAt).
## Output: the drawing; `buttons` with the place, key and label of each; an index into it, -1 = none.
import std/strutils
from std/unicode import runeLen
import gfx
import ../state/state, ../readtext/pictures
import parts
import gettext_i18n

useDomain "feedmatrix"

# mouse mode, like the toolbars of other Windows readers: program-wide actions above, below each pane its own
proc topButtons(): seq[(string, char)] =
  ## The buttons of the bar on top.
  ## Input:  none (the language set)
  ## Output: label and key of each button
  @[(tr("Refresh"), RefreshKey), (tr("Search"), '/'), (tr("Unread only"), 'u'), (tr("Undo"), UndoKey), (tr("Settings"), ','), (tr("Help"), '?')]

proc sourceButtons(): seq[(string, char)] =
  ## The buttons below SOURCES.
  ## Input:  none (the language set)
  ## Output: label and key of each button
  @[(tr("+ Add"), AddKey), (tr("Delete"), DelKey), (tr("Mark read"), 'R')]

proc storyButtons(): seq[(string, char)] =
  ## The buttons below STORIES.
  ## Input:  none (the language set)
  ## Output: label and key of each button
  @[(tr("▲ Prev"), 'k'), (tr("▼ Next"), 'j'), (tr("◀ Unread"), 'N'), (tr("Unread ▶"), 'n'), (tr("✓ Read"), 'r'), (tr("★ Star"), 's'),
    (tr("» Later"), 'x')]

proc readButtons(): seq[(string, char)] =
  ## The buttons below READ.
  ## Input:  none (the language set)
  ## Output: label and key of each button
  # translators: "View " becomes the name of the view (Auto, Feed, Text, Story): at least 5 characters, fill up with spaces
  let viewLabel = tr("View ")
  @[(viewLabel, 'v'), (tr("Open in browser"), 'o'), (tr("Copy link"), 'y'), (tr("Pictures"), 'i')]

proc buttonLit(key: char): bool =
  ## Switches show their state.
  ## Input:  key: the button's key
  ## Output: true: drawn as switched on
  case key
  of 'u': unreadOnly
  of 's': selectedStoryIndex < view.len and view[selectedStoryIndex].starred
  of 'x': selectedStoryIndex < view.len and view[selectedStoryIndex].later > 0
  of 'r': selectedStoryIndex < view.len and view[selectedStoryIndex].read
  of 'i': readFor != 0 and picturesOn(readRow.feedId)
  of '/': mode == mSearch
  else: false

proc button(x, y: float32, label: string, key: char): float32 =
  ## Draws one button of a bar at `y`, records it for the mouse; returns its width.
  ## Input:  x, y: its left edge and the bar's top; label: its text; key: the key a click presses
  ## Output: the width; the button drawn and added to `buttons`
  # the view button is as wide as its item "View " (5, like "Story") and shows the feed's view: the buttons after it stay put
  let width = cw * float32(label.runeLen + 2)
  let label = if key == 'v' and readFor != 0: ($viewOf(readRow.feedId)).capitalizeAscii else: label.strip()
  let height = barHeight() - 8
  let lit = buttonLit(key)
  fillRect(x, y + 4, width, height, if lit: colorSelected elif buttons.len == hoverButton: colorHover else: colorPanel)
  strokeRect(x, y + 4, width, height, if lit or buttons.len == hoverButton: colorAccent else: colorLine)
  text(x + (width - cw * float32(label.runeLen)) / 2, y + (barHeight() - rh) / 2, label, if lit: colorAccent else: colorText, lit)
  buttons.add Button(x: x, y: y + 4, w: width, h: height, key: key, label: (if key == 'v': tr("View: $1", [label]) else: label))
  width

proc buttonBar(left, y, width: float32, items: openArray[(string, char)], rightLabel = "", rightKey = '\0') =
  ## A row of buttons from `left`; those that do not fit in `width` are left out. `rightLabel`: one more at the right end.
  ## Input:  left, y, width: the bar's place; items: label and key of each button; rightLabel, rightKey: the button at the right
  ##         end, "" = none
  ## Output: the bar drawn, its buttons added to `buttons`
  fillRect(left, y, width, barHeight(), colorBar)
  hline(left, y + barHeight() - 1, width, colorLine)
  if left > 0: vline(left, y, barHeight(), colorLine)   # continues the pane border
  var right = left + width
  if rightLabel.len > 0:
    right -= cw * float32(rightLabel.runeLen + 2) + cw * 0.5
    discard button(right, y, rightLabel, rightKey)
  var x = left + cw * 0.5
  for (label, key) in items:
    if x + cw * float32(label.runeLen + 2) > right - cw: break
    x += button(x, y, label, key) + cw * 0.5

proc buttonAt*(mouseX, mouseY: float32): int =
  ## Index into `buttons` under the mouse, -1 = none.
  ## Input:  mouse position
  ## Output: the index, -1 = none
  for index, b in buttons:
    if mouseX >= b.x and mouseX < b.x + b.w and mouseY >= b.y and mouseY < b.y + b.h: return index
  -1

proc buttonBars*(width, panelBottom: float32) =
  ## Mouse mode: the bar on top and the one below each pane.
  ## Input:  width: the window's width; panelBottom: y where the panes end
  ## Output: the bars drawn, `buttons` filled
  let navWidth = layoutNavWidth
  let readWidth = width - layoutReadX
  buttonBar(0, chromeHeight(), width, topButtons(), tr("Keyboard mode"), ModeKey)
  # a hidden pane's buttons move under STORIES
  var storyItems = storyButtons()
  if navWidth == 0: storyItems = sourceButtons() & storyItems
  if readWidth == 0: storyItems.add readButtons()
  if navWidth > 0: buttonBar(0, panelBottom, navWidth, sourceButtons())
  buttonBar(navWidth, panelBottom, layoutStoriesWidth, storyItems)
  if readWidth > 0: buttonBar(layoutReadX, panelBottom, readWidth, readButtons())
  hline(0, panelBottom, width, colorLine)
