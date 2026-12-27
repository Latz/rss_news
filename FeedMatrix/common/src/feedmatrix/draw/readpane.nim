## Draws the READ pane.
##
## Input:  its place in the window; the story, its text and pictures, the scroll position and text mark from the shared state.
## Output: the drawing; readWrapped built anew when its content or width changed, layoutReadRows.
import std/[tables, sets]
from std/unicode import runeLen
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import ../state/state, ../readtext/readtext, ../readtext/pictures, ../input/input
import parts
import gettext_i18n

useDomain "feedmatrix"

proc markBar(x, y: float32, lineIndex: int) =
  ## The background of the marked part of a READ line.
  ## Input:  x, y: the line's place; lineIndex: index into readWrapped
  ## Output: the background drawn, nothing when no part of the line is marked
  let (markStart, markEnd) = (min(markFrom, markTo), max(markFrom, markTo))
  let line = readWrapped[lineIndex]
  if markStart == markEnd or lineIndex notin markStart.row .. markEnd.row or line.picture.len > 0: return
  let fromCol = if lineIndex == markStart.row: markStart.col else: 0
  let toCol = if lineIndex == markEnd.row: markEnd.col else: lineCells(line).runeLen
  if toCol > fromCol: fillRect(x + cw * float32(fromCol), y, cw * float32(toCol - fromCol), rh, colorSelected)

proc readLine(x, y: float32, cols: int, line: RLine) =
  ## One line of READ: a picture, a key with its value, or text.
  ## Input:  x, y: its place; cols: characters that fit; line: the line
  ## Output: the line drawn
  if line.picture.len > 0: drawBitmap(bitmapFor(line.picture), x, y, line.pictureW, line.pictureH)
  elif line.key.len > 0:
    text(x, y, line.key, colorDimmer, true)
    text(x + cw * KeyCols, y, line.text.fit(cols - KeyCols), line.color, line.bold)
  else: styledText(x, y, line.text, line.color, line.bold)

proc drawRead*(x, panelTop, width, height: float32) =
  ## Draws the READ pane; the text is only wrapped anew when something it depends on changed.
  ## Input:  x, panelTop, width, height: the pane's place
  ## Output: the pane drawn; readWrapped, readFirstVisibleLine and layoutReadRows updated
  fillRect(x, panelTop, width, height, colorPanel)
  panelTitle(x, panelTop, width, trx("READ", "pane"), focus == pRead)
  layoutReadRows = max(1, int((height - rh * 1.5) / rh))
  if readFor == 0:
    text(x + cw, panelTop + rh * 2, tr("no story selected"), colorDimmer)
    return
  let cols = max(10, int((width - readMargin()) / cw) - 2)
  # pictures: switched on / off, one arrived or failed, the pane's height (caps their size)
  let key = $readFor & "|" & $cols & "|" & $full.len & "|" & $loading & "|" & $viewOf(readRow.feedId) & "|" & $picturesOn(readRow.feedId) & "|" &
            $decoded.len & "|" & $failedPictures.len & "|" & $layoutReadRows
  if key != readKey:
    buildReadLines(cols)
    readKey = key
  readFirstVisibleLine = clamp(readFirstVisibleLine, 0, readMax())
  textR(x + width - cw, panelTop, (if readWrapped.len <= layoutReadRows: tr("all") else: $(100 * min(readFirstVisibleLine + layoutReadRows, readWrapped.len) div readWrapped.len) & "%"), colorDim)
  let textX = x + readMargin()
  let firstY = panelTop + rh * 1.5
  clipPush(x, firstY, width, layoutReadRows.float32 * rh)   # a picture partly scrolled out stops at the pane's edges
  defer: clipPop()
  for lineIndex in max(0, readFirstVisibleLine - layoutReadRows) ..< readFirstVisibleLine:   # pictures starting above
    let line = readWrapped[lineIndex]
    if line.picture.len > 0: drawBitmap(bitmapFor(line.picture), textX, firstY + rh * float32(lineIndex - readFirstVisibleLine), line.pictureW, line.pictureH)
  var y = firstY
  for lineIndex in readFirstVisibleLine ..< min(readWrapped.len, readFirstVisibleLine + layoutReadRows):
    markBar(textX, y, lineIndex)
    readLine(textX, y, cols, readWrapped[lineIndex])
    y += rh
  scrollbar(x + width, panelTop + rh * 1.5, layoutReadRows.float32 * rh, layoutReadRows, readWrapped.len, readFirstVisibleLine, wide = true)   # only when the text does not fit
