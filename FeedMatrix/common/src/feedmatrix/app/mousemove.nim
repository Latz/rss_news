## The moving mouse: dragging (pane borders, scrollbars, marking text) and highlighting what is under it.
##
## Input:  a mouse position in window coordinates, the button's release, the mouse leaving the window; `dragging` says what is held:
##         1 border of SOURCES, 2 border of READ, 3 / 4 / 5 scrollbar of STORIES / SOURCES / READ, 6 marking text.
## Output: pane widths, scroll positions, the text mark and the hover state in the shared state, a repaint request; the
##         settings saved after a drag of a border. startBarDrag: whether a scrollbar was hit.
import std/[math, times]
import reader2/settings
import gfx
import win
import ../state/state, ../input/input, ../draw/draw
import hittest, hover, scrolling

proc dragTo(mouseX, mouseY: float32) =
  ## The mouse is at this point with the button held: moves what `dragging` names.
  ## Input:  mouse position
  ## Output: pane width, scroll position or text mark in the shared state, a repaint request
  case dragging
  of 1: navCols = clamp(int(round(mouseX / cw)), NavCols.a, NavCols.b)
  of 2: readPct = clamp(int(round((layoutWidth - mouseX) / max(1'f32, layoutWidth - layoutNavWidth) * 100)), ReadPcts.a, ReadPcts.b)
  of 3: dragListBar(mouseY)
  of 4: dragNavBar(mouseY)
  of 5: dragReadBar(mouseY)
  of 6:   # marking text; above or below the pane it scrolls on
    if mouseY < layoutTopY + rh * 1.5: readFirstVisibleLine = max(0, readFirstVisibleLine - 1)
    elif mouseY >= layoutTopY + rh * (1.5 + layoutReadRows.float32): readFirstVisibleLine = min(readMax(), readFirstVisibleLine + 1)
    markTo = readGap(mouseX, mouseY)
  else: discard
  invalidate()

proc startBarDrag*(mouseX, mouseY: float32): bool =
  ## A press on a scrollbar jumps there and starts dragging it; false: there is none.
  ## Input:  mouse position
  ## Output: true: a scrollbar was hit; `dragging` set and the pane scrolled there
  if onReadBar(mouseX, mouseY): dragging = 5
  elif onNavBar(mouseX, mouseY): dragging = 4
  elif mouseX >= layoutNavWidth and onListBar(mouseX, mouseY): dragging = 3
  else: return false
  dragTo(mouseX, mouseY)
  true

proc appMouseMove*(mouseX, mouseY: float32) =
  ## The mouse moved: goes on dragging, or lights up what is under it.
  ## Input:  mouse position
  ## Output: the hover... variables or the dragged thing changed; a repaint request only when something changed
  if dragging != 0:
    dragTo(mouseX, mouseY)
    return
  if pickerMenu.len > 0:   # the right-click menu: the highlight follows the mouse, nothing behind it lights up
    let row = pickerRowAt(mouseX, mouseY)
    if row >= 0 and pickerTop + row != pickerSel:
      pickerSel = pickerTop + row
      invalidate()
    return
  let overButton = buttonAt(mouseX, mouseY)
  if overButton != hoverButton:
    hoverButton = overButton
    invalidate()
  let row = storyRowAt(mouseX, mouseY)
  if row != hoverRow:
    hoverRow = row
    invalidate()
  let link = linkUnder(mouseX, mouseY)
  let info = if link > 0: "" else: hoverInfo(mouseX, mouseY, row)
  if link != hoverLink or info != hoverText:
    hoverLink = link
    hoverText = info
    if link > 0 or info.len > 0: hoverAt = epochTime()
    invalidate()

proc appMouseUp*() =
  ## The left button was released: ends dragging.
  ## Input:  none (dragging)
  ## Output: `dragging` = 0; settings.json written after a pane border was moved
  if dragging != 0:
    if dragging < 3: savePrefs()
    if dragging == 3: invalidate()   # the next frame may load more headlines
    dragging = 0

proc appMouseLeave*() =
  ## The mouse left the window: nothing is lit any more.
  ## Input:  none
  ## Output: the hover... variables cleared, a repaint request if one was set
  if hoverRow != -1 or hoverButton != -1 or hoverLink != 0 or hoverText.len > 0:
    hoverRow = -1
    hoverButton = -1
    hoverLink = 0
    hoverText = ""
    invalidate()
