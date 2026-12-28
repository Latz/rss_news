## Draws the picker (found feeds, fitting names, stale feeds, a feed's menu) and the undo list over the window.
##
## Input:  the window's size; the picker's state, the undo log and the selected entry from the shared state.
## Output: the drawing; the picker's place and rows for clicks (pickerX, pickerY, pickerWidth, pickerTop, pickerRows).
from std/unicode import runeLen
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
from feedseeker import seekBusy, seekProgress
import ../state/state, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc menuBox*(width, height: float32): tuple[x, y, w, h: float32, cols: int] =
  ## A feed's right-click menu or the question before deleting: right of the mouse or in the middle, as wide as its longest line, kept inside the window.
  ## Input:  width, height: the window's size
  ## Output: x, y, w, h: the box; cols: characters that fit in a line
  result.cols = max(pickerSite.runeLen, pickerNote.runeLen)
  for entry in picker: result.cols = max(result.cols, entry.title.runeLen)
  result.cols = min(result.cols + 2, max(4, int(width / cw) - 1))
  result.w = cw * float32(result.cols)
  result.h = rh * float32(picker.len + 2 + ord(pickerNote.len > 0))
  if pickerMenuX < 0: return (max(0'f32, (width - result.w) / 2), max(0'f32, (height - result.h) / 2), result.w, result.h, result.cols)
  result.x = max(2'f32, min(pickerMenuX + cw, width - result.w - 2))
  result.y = max(2'f32, min(pickerMenuY, height - result.h - 2))

proc pickerTitle(): string =
  ## The picker's heading, by what it is open for.
  ## Input:  none (the picker... variables)
  ## Output: the text
  if pickerMenu.len > 0: pickerSite
  elif pickerFill.len > 0 or pickerDel: tr("WHICH ONE: $1", [pickerSite])
  elif pickerStories.len > 0: tr("ALERTS") & ": " & trn("$1 new story", "$1 new stories", picker.len, picker.len)
  elif pickerGo: tr("STALE: $1", [pickerSite])
  else: tr("FEEDS ON $1", [pickerSite])

proc pickerHint(): string =
  ## The picker's key hint, by what it is open for.
  ## Input:  none (the picker... variables)
  ## Output: the text
  if pickerFill.len > 0: tr("j/k choose   Enter or click take   Esc back")
  elif pickerGo or pickerStories.len > 0: tr("j/k choose   Enter or click go there   Esc cancel")
  elif pickerDel: tr("j/k choose   Enter or click delete (asks first)   Esc cancel")
  else: tr("j/k choose   Enter or click add   Esc cancel")

proc pickerEntry(x, rowY, boxWidth: float32, pickerIndex, cols: int) =
  ## One entry of the picker, highlighted when chosen.
  ## Input:  x, rowY, boxWidth: the row's place; pickerIndex: the entry; cols: characters of the box
  ## Output: the row drawn
  let feed = picker[pickerIndex]
  let chosen = pickerIndex == pickerSel
  if chosen:
    fillRect(x, rowY, boxWidth, rh, colorSelected)
    fillRect(x, rowY, 3, rh, colorAccent)
  if pickerFill.len > 0 or pickerMenu.len > 0:   # a name or a menu entry: the title alone
    text(x + cw, rowY, feed.title.fit(cols - 2), colorBright, chosen)
    return
  let name = (if feed.title.len > 0: feed.title elif feed.linkTitle.len > 0: feed.linkTitle else: tr("(no title)"))
  let nameCols = min(36, cols div 3)
  let kindCols = if pickerDel: min(20, cols div 4) else: 4   # a folder name needs more room
  text(x + cw, rowY, name.fit(nameCols), colorBright, chosen)
  text(x + cw * float32(nameCols + 2), rowY, if pickerDel: feed.kind.fit(kindCols) else: feed.kind, colorDim)
  text(x + cw * float32(nameCols + kindCols + 3), rowY, feed.url.fit(max(4, cols - nameCols - kindCols - 4)), colorText)

proc drawPicker*(width, height: float32) =
  ## :add found several feeds: one line each (feed title, kind, address), the chosen one highlighted.
  ## Also the name choice of Tab, :stale, :del (feed title, folder, address), the new alert stories (feed title, headline) and a feed's right-click menu.
  ## Input:  width, height: the window's size
  ## Output: the box drawn; pickerX, pickerY, pickerWidth, pickerTop and pickerRows for the mouse
  var cols = clamp(int(width / cw) - 4, 20, 110)
  let rows = min(picker.len, max(1, int(height / rh) - 6))
  let top = clamp(pickerSel - rows div 2, 0, max(0, picker.len - rows))
  var boxWidth = cw * float32(cols)
  var boxHeight = rh * float32(rows + 4)
  var x = max(0'f32, (width - boxWidth) / 2)
  var y = max(0'f32, (height - boxHeight) / 2)
  if pickerMenu.len > 0: (x, y, boxWidth, boxHeight, cols) = menuBox(width, height)
  fillRect(x - 2, y - 2, boxWidth + 4, boxHeight + 4, colorAccent)
  fillRect(x, y, boxWidth, boxHeight, colorBar)
  text(x + cw, y, pickerTitle().fit(cols - 2), colorAccent, true)
  if pickerMenu.len > 0 and pickerNote.len > 0:
    y += rh   # the rows below start one line lower
    text(x + cw, y, pickerNote.fit(cols - 2), colorDim)
  (pickerX, pickerY, pickerWidth, pickerTop, pickerRows) = (x, y + rh * 1.5, boxWidth, top, rows)
  for visibleRow in 0 ..< rows:
    pickerEntry(x, y + rh * (float32(visibleRow) + 1.5), boxWidth, top + visibleRow, cols)
  if pickerMenu.len > 0: return   # no key hint: it would set the menu's width
  text(x + cw, y + rh * (float32(rows) + 2.5), pickerHint(), colorDim)

proc drawUndo*(width, height: float32) =
  ## Ctrl-z: the last changes, newest first; Enter takes the chosen one back (only that one).
  ## Input:  width, height: the window's size
  ## Output: the box drawn
  let cols = clamp(int(width / cw) - 4, 20, 100)
  let rows = min(undoLog.len, max(1, int(height / rh) - 6))
  let top = clamp(undoSel - rows div 2, 0, max(0, undoLog.len - rows))
  let boxWidth = cw * float32(cols)
  let boxHeight = rh * float32(rows + 4)
  let x = max(0'f32, (width - boxWidth) / 2)
  let y = max(0'f32, (height - boxHeight) / 2)
  let now = nowUnix()
  fillRect(x - 2, y - 2, boxWidth + 4, boxHeight + 4, colorAccent)
  fillRect(x, y, boxWidth, boxHeight, colorBar)
  text(x + cw, y, trn("UNDO  $1 change", "UNDO  $1 changes", undoLog.len, undoLog.len).fit(cols - 2), colorAccent, true)
  for visibleRow in 0 ..< rows:
    let listIndex = top + visibleRow
    let entry = undoLog[undoLog.high - listIndex]
    let rowY = y + rh * (float32(visibleRow) + 1.5)
    if listIndex == undoSel:
      fillRect(x, rowY, boxWidth, rh, colorSelected)
      fillRect(x, rowY, 3, rh, colorAccent)
    let lost = entry.kind == ukDelFeed and entry.lost
    text(x + cw, rowY, ageStr(max(0'i64, now - entry.at)), colorDim)
    text(x + cw * 7, rowY, entry.label.fit(cols - 8), if lost: colorDimmer else: colorBright, listIndex == undoSel)
  text(x + cw, y + rh * (float32(rows) + 2.5), tr("j/k choose   Enter undo this one   Esc cancel"), colorDim)
