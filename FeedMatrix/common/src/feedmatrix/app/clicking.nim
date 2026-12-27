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
  let row = pickerRowAt(mouseX, mouseY)
  if row >= 0:
    pickerSel = pickerTop + row
    pickerChoose()
    invalidate()
  elif pickerMenu.len > 0:
    pickerClose()
    invalidate()

proc clickSources(mouseX, mouseY: float32, double: bool) =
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
  focus = pStories
  storyMarkId = 0
  if mouseY < layoutListY: sortBy(headerCol(mouseX - layoutStoriesX))
  else:
    let storyIndex = firstVisibleStoryIndex + rowAt(mouseY - layoutListY)
    if storyIndex >= 0 and storyIndex < view.len:
      selectStory(storyIndex, mouse = true)
      if double: openSel()

proc clickRead(mouseX, mouseY: float32, double: bool) =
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
  if picker.len > 0:
    clickPicker(mouseX, mouseY)
    return
  let hit = buttonAt(mouseX, mouseY)
  if hit >= 0:
    pressButton(buttons[hit].key)
    return
  if mouseY < layoutTopY + rh or (layoutBottomY > 0 and mouseY >= layoutBottomY): return   # top strip, button bars, status line
  dragging = borderAt(mouseX)
  if dragging != 0 or startBarDrag(mouseX, mouseY): return
  if mouseX < layoutNavWidth: clickSources(mouseX, mouseY, double)
  elif mouseX < layoutStoriesX + layoutStoriesWidth: clickStories(mouseX, mouseY, double)
  elif layoutReadRows > 0: clickRead(mouseX, mouseY, double)
  invalidate()
