## The left mouse button: choice list, buttons, column titles, rows, links, start of a drag.
##
## Input:  a mouse position in window coordinates, and whether it is a double click.
## Output: selection, focus, sorting, folding or the start of a drag in the shared state, a repaint request; a link or story
##         opened in the browser.
import gfx
import win
import ../state/state, ../model/model, ../readtext/readtext, ../input/input, ../draw/draw
import ../commands/commands
import hittest, mousemove

proc clickPicker(mouseX, mouseY: float32) =
  ## A click on an entry takes it; elsewhere it closes the right-click menu, else does nothing (Esc cancels).
  ## Input:  mouse position
  ## Output: the entry chosen or the menu closed, a repaint request
  let row = pickerRowAt(mouseX, mouseY)
  if row >= 0:
    pickerSel = pickerTop + row
    pickerChoose()
    invalidate()
  elif pickerMenu.len > 0:
    pickerClose()
    invalidate()

proc clickSources(mouseX, mouseY: float32, double: bool) =
  ## A click in SOURCES: selects the row; on a folder's or group's sign, or as a double click beside it, folds or unfolds
  ## it.
  ## Input:  mouse position; double: a double click
  ## Output: focus, selected row, story list and folding in the shared state
  setFocus(pSources)
  let navIndex = firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh)
  if navIndex notin 0 ..< nav.len: return
  if navIndex != selectedNavIndex:
    selectedNavIndex = navIndex
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
  if navIndex == selectedNavIndex and navIndex < nav.len and nav[navIndex].kind in {nkFolder, nkErrors, nkFeatured, nkSearches}:   # double click, or a click on its "+" / "-": fold / unfold
    let signX = cw * float32(1 + nav[navIndex].depth * 2)
    let onSign = mouseX >= signX and mouseX < signX + cw * 2
    if double != onSign: toggleFold()   # on the sign the first click of a double click has toggled already

proc clickStories(mouseX, mouseY: float32, double: bool) =
  ## A click in STORIES: a column title sorts, a row selects its story, a double click opens it.
  ## Input:  mouse position; double: a double click
  ## Output: focus, sorting or selection in the shared state; a story opened in the browser
  focus = pStories
  storyMarkId = 0
  if mouseY < layoutListY: sortBy(headerCol(mouseX - layoutStoriesX))
  else:
    let storyIndex = firstVisibleStoryIndex + rowAt(mouseY - layoutListY)
    if storyIndex >= 0 and storyIndex < view.len:
      selectStory(storyIndex, mouse = true)
      if double: openSel()

proc clickRead(mouseX, mouseY: float32, double: bool) =
  ## A click in READ: opens the link or title under the mouse, else starts marking text; a double click opens the story.
  ## Input:  mouse position; double: a double click
  ## Output: focus, text mark and `dragging` in the shared state; a page opened in the browser
  setFocus(pRead)
  markTo = markFrom
  lineMark = false
  let linkNumber = linkUnder(mouseX, mouseY)
  if linkNumber > 0:
    if not double: openLink(linkNumber)     # the second click of a double click would open it twice
  elif overTitle(mouseX, mouseY):
    if not double: openSel()
  elif double: openSel()
  else:   # 6: marking text (Ctrl-c copies it)
    markFrom = readGap(mouseX, mouseY)
    markTo = markFrom
    dragging = 6

proc appClick*(mouseX, mouseY: float32, double: bool) =
  ## The left button went down: passes the click on to the choice list, a button, a border, a scrollbar or the pane under
  ## it.
  ## Input:  mouse position; double: a double click
  ## Output: changes of the shared state (see the click... procs), a repaint request
  if picker.len > 0:
    clickPicker(mouseX, mouseY)
    return
  let hit = buttonAt(mouseX, mouseY)
  if hit >= 0: pressButton(buttons[hit].key)
  elif mouseY >= layoutTopY + rh and (layoutBottomY <= 0 or mouseY < layoutBottomY):   # not the top strip, button bars, status line
    dragging = borderAt(mouseX)
    if dragging == 0 and not startBarDrag(mouseX, mouseY):
      if mouseX < layoutNavWidth: clickSources(mouseX, mouseY, double)
      elif mouseX < layoutStoriesX + layoutStoriesWidth: clickStories(mouseX, mouseY, double)
      elif layoutReadRows > 0: clickRead(mouseX, mouseY, double)
      invalidate()
