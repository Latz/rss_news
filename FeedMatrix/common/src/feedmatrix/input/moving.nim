## Moving: the selection in SOURCES and STORIES, the text in READ, the focus, back and forth through the sources, `V` ranges.
##
## Input:  a step, position, direction or the key of a move with its count; the focus and layout of the shared state.
## Output: selection, scroll position, focus and marks in the shared state; the headline left behind marked read, a clicked one
##         counted as use of its feed. moveChar: whether the key was a move.
import std/[sequtils, strutils, times]
import queries/queries
import ../cmdline/cmdline, ../state/state, ../model/model, ../readtext/readtext
import gettext_i18n

useDomain "feedmatrix"

proc readMax*(): int =
  ## How far READ can be scrolled down.
  ## Input:  none (readWrapped, layoutReadRows)
  ## Output: the largest readFirstVisibleLine, 0 = everything fits
  max(0, readWrapped.len - layoutReadRows)

proc selectStory*(storyIndex: int, mouse = false) =
  ## Selecting another headline leaves the current one: that counts as read. A click on a headline is one use of its feed.
  ## Input:  storyIndex: index into view, clamped; mouse: true = clicked
  ## Output: selectedStoryIndex, scrolled into view; the headline left marked read, the feed's use counted
  while storyIndex > view.high and growView(): discard
  let newIndex = clamp(storyIndex, 0, view.high)
  let marking = storyMarkId != 0   # `V`: moving marks a range, nothing counts as read
  jumps.note(shownSource)
  if newIndex != selectedStoryIndex and not marking:
    creditDwell()
    markRead(selectedStoryIndex, true)
  if mouse and markAboveRead: markReadAbove(newIndex)
  let again = mouse and selMouse and newIndex == selectedStoryIndex   # second click of a double click: counted already
  selectedStoryIndex = newIndex
  selSince = epochTime()
  selMouse = mouse
  if mouse and not again and selectedStoryIndex < view.len: database.bumpRank(view[selectedStoryIndex].feedId, nowUnix())
  picked = not marking
  ensureVisible()

proc stepFeed*(delta: int) =
  ## Another SOURCES row: its stories, from the top.
  ## Input:  delta: rows, negative = up
  ## Output: selectedNavIndex, the story list rebuilt; nothing at the ends of the list
  let newIndex = clamp(selectedNavIndex + delta, 0, nav.high)
  if newIndex != selectedNavIndex:
    selectedNavIndex = newIndex
    ensureNavVisible()
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0

proc moveMarkCursor(row: int) =
  ## `V`: the marked lines end at `row`, which READ keeps in view.
  ## Input:  row: index into readWrapped, clamped
  ## Output: markCursor, the mark, the scroll position
  markCursor = clamp(row, 0, readWrapped.high)
  if markCursor < readFirstVisibleLine: readFirstVisibleLine = markCursor
  elif markCursor >= readFirstVisibleLine + layoutReadRows: readFirstVisibleLine = clamp(markCursor - layoutReadRows + 1, 0, readMax())
  setLineMark()

proc moveSel*(delta: int) =
  ## Moves in the pane with the focus: the selection, in READ the text or the end of the `V` mark.
  ## Input:  delta: rows, negative = up
  ## Output: selection, scroll position or mark
  case focus
  of pSources: stepFeed(delta)
  of pStories:
    if view.len > 0: selectStory(selectedStoryIndex + delta)
  of pRead:
    if lineMark: moveMarkCursor(markCursor + delta)
    else: readFirstVisibleLine = clamp(readFirstVisibleLine + delta, 0, readMax())

proc gotoSel*(position: int) =
  ## Goes to a place in the pane with the focus.
  ## Input:  position: index of the row, clamped
  ## Output: selection, scroll position or mark
  case focus
  of pSources: moveSel(position - selectedNavIndex)
  of pStories:
    if view.len > 0: selectStory(position)
  of pRead:
    if lineMark: moveMarkCursor(position)
    else: readFirstVisibleLine = clamp(position, 0, readMax())

proc lastIndex*(): int =
  ## The last place gotoSel can go to in the pane with the focus; loads the headlines still missing.
  ## Input:  none (focus)
  ## Output: the index, -1 = an empty list
  case focus
  of pSources: nav.high
  of pStories:
    # shortcut: at most about 10 000 headlines at once (0.1 s; all 245 000: 5 s), G again goes on; `T` by age shows the oldest at once
    while view.len < 5000 and growView(): discard
    view.high
  of pRead: (if lineMark: readWrapped.high else: readMax())

proc startLineMark*() =
  ## `V` in READ: the top line shown is marked; j/k, paging, gg/G move the mark's end, y / Ctrl-c copy, Esc ends.
  ## Input:  none (focus, readFirstVisibleLine)
  ## Output: lineMark, markAnchor, markCursor and the mark; nothing outside READ
  if focus != pRead or readWrapped.len == 0: return
  lineMark = true
  markAnchor = clamp(readFirstVisibleLine, 0, readWrapped.high)
  markCursor = markAnchor
  setLineMark()

proc startStoryMark*() =
  ## `V` in STORIES: the moves extend the range from here, r / s / x act on it, `V` / Esc end it.
  ## Input:  none (selectedStoryIndex)
  ## Output: storyMarkId, 0 = the mark ended
  if storyMarkId != 0: storyMarkId = 0
  elif selectedStoryIndex < view.len:
    storyMarkId = view[selectedStoryIndex].id
    picked = false

proc visibleStory(key: char, step: int): int =
  ## `H` / `M` / `L`: the top / middle / bottom headline shown, inside the scroll margin so that the list stays put.
  ## Input:  key: `H`, `M` or `L`; step: the typed count, at least 1: the n-th from the top / bottom
  ## Output: index into view
  let first = firstVisibleStoryIndex
  var last = first
  var used = 0'f32
  for index in first .. view.high:
    used += storyH(index)
    if used > layoutListHeight: break
    last = index
  let margin = min(2, listRows() div 4)
  let top = if first > 0: min(last, first + margin) else: first
  let bottom = if last < view.high: max(top, last - margin) else: last
  case key
  of 'H': min(bottom, top + step - 1)
  of 'L': max(top, bottom - step + 1)
  else: (first + last) div 2

proc jumpSource*(dir: int) =
  ## Ctrl-o / Backspace, Ctrl-i: back / forth through the sources worked in; those not listed now are passed over.
  ## Input:  dir: -1 = back, 1 = forth
  ## Output: the source selected, or statusMessage when there is none
  if dir < 0: jumps.note(shownSource)
  var at = jumps.at + dir
  while at >= 0 and at < jumps.list.len:
    let (kind, id) = parseSourceKey(jumps.list[at])
    for index, row in nav:
      if row.kind == kind and row.id == id:
        jumps.at = at
        stepFeed(index - selectedNavIndex)
        return
    at += dir
  statusMessage = if dir < 0: tr("no older source") else: tr("no newer source")

proc pageRows*(): int =
  ## How many rows a page key moves in the pane with the focus.
  ## Input:  none (focus, layout)
  ## Output: the number, at least 1
  case focus
  of pSources: max(1, layoutNavRows - 1)
  of pStories: max(1, listRows() - 1)
  of pRead: max(1, layoutReadRows - 2)

proc maxPane*(): Pane =
  ## The rightmost pane the focus can go to.
  ## Input:  none (showRead, layoutReadRows)
  ## Output: pRead while it is shown, else pStories
  (if showRead and layoutReadRows > 0: pRead else: pStories)

proc nextUnread*(dir: int) =
  ## `n` / `N`: selects the next unread headline.
  ## Input:  dir: 1 = down, -1 = up
  ## Output: the selection, or statusMessage when there is none
  var index = selectedStoryIndex + dir
  while index >= 0:
    if index >= view.len:
      # further down only while the source has unread stories that are not loaded
      if query.strip().len > 0 or view.countIt(not it.read) >= nav[selectedNavIndex].unread or not growView(): break
      index = selectedStoryIndex + 1
      continue
    if not view[index].read:
      selectStory(index)
      return
    index += dir
  statusMessage = tr("no more unread")

proc focusStep*(delta: int) =
  ## Moves the focus to the pane beside.
  ## Input:  delta: 1 = right, -1 = left
  ## Output: focus (setFocus); it stays at the outer panes
  setFocus(Pane(clamp(ord(focus) + delta, 0, ord(maxPane()))))

proc moveChar*(key: char, count: int): bool =
  ## The moves of normal mode (`count` = typed count, 0 = none); false: not a move.
  ## Input:  key: the character; count: as above
  ## Output: true: the key was a move and is done
  let step = max(1, count)
  case key
  of 'j': moveSel(step)
  of 'k': moveSel(-step)
  of 'g': gotoSel(step - 1)
  of 'G': gotoSel(if count > 0: count - 1 else: lastIndex())
  of 'h': focusStep(-1)
  of 'l': focusStep(1)
  of 'J': stepFeed(step)
  of 'K': stepFeed(-step)
  of 'n': nextUnread(1)
  of 'N': nextUnread(-1)
  of 'H', 'M', 'L':
    if focus == pStories and view.len > 0: selectStory(visibleStory(key, step))
  else: return false
  true
