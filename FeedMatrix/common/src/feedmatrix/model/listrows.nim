## Rows and columns of the lists: row heights, what stays in view, the columns of STORIES.
##
## Input:  the lists, the selection and the layout of the last frame from the shared state; a place in STORIES in pixels.
## Output: a height, row or column; ensureVisible and ensureNavVisible move the first visible row.
import std/strutils
from std/unicode import runeLen
import gfx
import ../state/state

proc storyH*(storyIndex: int): float32 =
  ## Two lines only for a headline that wraps; a longer title always needs a second line, a shorter one never.
  if wrapHeadlines and layoutTitleChars > 0 and storyIndex < view.len and view[storyIndex].title.runeLen > layoutTitleChars: rh * 2 else: rh

proc listRows*(): int = max(1, layoutListRows)

proc rowAt*(y: float32): int =
  ## The row offset from firstVisibleStoryIndex under y (in list coordinates, 0 = top of the first row).
  if not wrapHeadlines: return int(y / rh)
  var top = 0'f32
  while true:
    let rowHeight = storyH(firstVisibleStoryIndex + result)
    if y < top + rowHeight or firstVisibleStoryIndex + result >= view.len: return
    top += rowHeight
    inc result

proc ensureVisible*() =
  listFree = false
  let rows = listRows()
  let margin = min(2, rows div 4)
  if selectedStoryIndex < firstVisibleStoryIndex + margin: firstVisibleStoryIndex = max(0, selectedStoryIndex - margin)
  if not wrapHeadlines or layoutListHeight <= 0:
    if selectedStoryIndex > firstVisibleStoryIndex + rows - 1 - margin: firstVisibleStoryIndex = max(0, selectedStoryIndex - rows + 1 + margin)
    return
  # rows differ in height: move the top down until the selection (plus margin) fits
  let last = min(view.high, selectedStoryIndex + margin)
  if last - firstVisibleStoryIndex > rows * 2: firstVisibleStoryIndex = max(0, last - rows * 2)   # a long jump (G): skip most of the walk
  proc bottom(): float32 =
    for storyIndex in firstVisibleStoryIndex .. last: result += storyH(storyIndex)
  while firstVisibleStoryIndex < selectedStoryIndex and bottom() > layoutListHeight: inc firstVisibleStoryIndex

proc ensureNavVisible*() =
  navFree = false
  let rows = max(1, layoutNavRows)
  if selectedNavIndex < firstVisibleNavIndex: firstVisibleNavIndex = selectedNavIndex
  if selectedNavIndex >= firstVisibleNavIndex + rows: firstVisibleNavIndex = selectedNavIndex - rows + 1

proc showSource*(): bool =
  ## The SOURCE column tells the stories of several feeds apart; the stories of one feed all have the same source.
  nav[selectedNavIndex].kind != nkFeed or query.strip().len > 0

proc titleCol*(): int = (if showSource(): 20 else: 8)   ## first character column of the headlines

proc headerCol*(px: float32): SortCol =
  ## Column under x (pixels from the left of STORIES); mirrors drawStories.
  let pixelColumn = px / cw
  if pixelColumn < 3: scNone elif pixelColumn < 8: scAge elif showSource() and pixelColumn < 20: scSource else: scTitle
