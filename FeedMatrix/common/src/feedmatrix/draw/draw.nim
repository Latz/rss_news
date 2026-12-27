## One frame: top strip, SOURCES, STORIES, READ, status line, button bars, and what lies over them.
##
## Input:  the window's size and the shared state.
## Output: the frame drawn and the layout for the mouse in the shared state; another frame asked for when the render target was
##         lost. This file also passes on what the other modules of the folder draw.
import gfx
import win
import ../state/state, ../undo/undo
import parts, sourcespane, storiespane, readpane, helpbox, popups, statusline, buttonbars
export parts, sourcespane, storiespane, readpane, helpbox, popups, statusline
export buttonbars except buttonBars

proc drawOverlay(width, height: float32) =
  ## Draws the box that lies over the panes: help, picker or undo list.
  ## Input:  width, height: the window's size
  ## Output: the box drawn, nothing when none is open
  if showHelp: drawHelp(width, height)
  elif picker.len > 0: drawPicker(width, height)
  elif undoOpen: drawUndo(width, height)

proc render*() =
  ## Draws the whole window: layout first, then bars, panes, status line and the box above them.
  ## Input:  none (the shared state, the window's size)
  ## Output: the window's content; the layout... variables and `buttons` for the mouse; a repaint request when the drawing
  ##         target was lost
  if not gfxHasTarget() and not gfxEnsureTarget(): return
  let (width, height) = clientSize()
  gfxBegin()
  clear(colorBackground)
  if chromeHeight() > 0: drawHeader(width)
  layoutPanes(width)
  let panelTop = layoutTopY
  let panelBottom = height - chromeHeight() - barHeight()
  layoutBottomY = panelBottom
  buttons.setLen(0)
  let navWidth = layoutNavWidth
  let readWidth = width - layoutReadX
  if barHeight() > 0: buttonBars(width, panelBottom)
  if navWidth > 0:
    drawNav(0, panelTop, navWidth, panelBottom - panelTop)
    vline(navWidth - 1, panelTop, panelBottom - panelTop, colorLine)
  else: layoutNavRows = 0
  drawStories(navWidth, panelTop, layoutStoriesWidth, panelBottom - panelTop)
  if readWidth > 0:
    vline(layoutReadX, panelTop, panelBottom - panelTop, colorLine)
    drawRead(layoutReadX + 1, panelTop, readWidth - 1, panelBottom - panelTop)
  else:
    layoutReadRows = 0
    if focus == pRead: focus = pStories
  if chromeHeight() > 0 or mode != mNormal: drawStatus(height - rh, width)
  drawOverlay(width, height)
  if not gfxEnd():
    gfxDropTarget()
    invalidate()
