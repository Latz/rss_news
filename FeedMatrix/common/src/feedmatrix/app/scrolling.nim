## Scrolling the three panes with the wheel and by their scrollbars; the selection stays where it is.
##
## Input:  wheel steps with the Ctrl key and mouse column, or the mouse height while a scrollbar is dragged.
## Output: the first visible row of the pane in the shared state; headlines leaving over the top edge marked read in the
##         database; with Ctrl another font size.
import std/math
import gfx
import win
import ../state/state, ../model/model, ../input/input

proc scrollList(newTop: int) =
  ## The list moves, the selection stays; headlines leaving over the top edge count as read.
  ## Input:  newTop: index of the headline wanted on top, clamped to the list
  ## Output: firstVisibleStoryIndex, listFree; the headlines scrolled out marked read
  let old = firstVisibleStoryIndex
  firstVisibleStoryIndex = clamp(newTop, 0, view.len)   # view.len: the last headline has left over the top edge too
  for storyIndex in old ..< firstVisibleStoryIndex: markRead(storyIndex, true, reading = false)
  listFree = true

proc dragListBar*(mouseY: float32) =
  ## The thumb's centre follows the mouse (inverse of draw.scrollbar, total = view.len + rows).
  ## Input:  mouseY: y of the mouse in the window
  ## Output: STORIES scrolled there (scrollList)
  let thumb = max(8'f32, layoutListHeight * layoutListRows.float32 / float32(view.len + layoutListRows))
  let thumbFraction = clamp((mouseY - layoutListY - thumb / 2) / max(1'f32, layoutListHeight - thumb), 0, 1)
  scrollList(int(round(thumbFraction * float32(view.len))))

proc dragNavBar*(mouseY: float32) =
  ## The same for the scrollbar of SOURCES.
  ## Input:  mouseY: y of the mouse in the window
  ## Output: firstVisibleNavIndex, navFree
  let trackHeight = layoutNavRows.float32 * rh
  let thumb = max(8'f32, trackHeight * layoutNavRows.float32 / float32(nav.len))
  let thumbFraction = clamp((mouseY - layoutTopY - rh - thumb / 2) / max(1'f32, trackHeight - thumb), 0, 1)
  firstVisibleNavIndex = int(round(thumbFraction * float32(nav.len - layoutNavRows)))
  navFree = true

proc dragReadBar*(mouseY: float32) =
  ## The same for the scrollbar of READ.
  ## Input:  mouseY: y of the mouse in the window
  ## Output: readFirstVisibleLine
  let trackHeight = layoutReadRows.float32 * rh
  let thumb = max(8'f32, trackHeight * layoutReadRows.float32 / float32(readWrapped.len))
  let thumbFraction = clamp((mouseY - layoutTopY - rh * 1.5 - thumb / 2) / max(1'f32, trackHeight - thumb), 0, 1)
  readFirstVisibleLine = clamp(int(round(thumbFraction * float32(readWrapped.len - layoutReadRows))), 0, readMax())

proc appWheel*(wheelSteps: int, ctrlHeld: bool, mouseX: float32) =
  ## The mouse wheel: scrolls the pane under the mouse by 3 lines a step; with Ctrl it changes the font size.
  ## Input:  wheelSteps: steps, positive = up; ctrlHeld: Ctrl is down; mouseX: x of the mouse in the window
  ## Output: scroll position or font size, a repaint request
  if ctrlHeld: fontStep(if wheelSteps > 0: 1 else: -1)
  elif layoutReadRows > 0 and mouseX >= layoutReadX:
    readFirstVisibleLine = clamp(readFirstVisibleLine - wheelSteps * 3, 0, readMax())
  elif mouseX < layoutNavWidth:   # the list moves, the selection stays
    firstVisibleNavIndex = clamp(firstVisibleNavIndex - wheelSteps * 3, 0, max(0, nav.len - max(1, layoutNavRows)))
    navFree = true
  else: scrollList(firstVisibleStoryIndex - wheelSteps * 3)
  invalidate()
