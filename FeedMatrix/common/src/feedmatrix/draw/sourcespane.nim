## Draws the SOURCES pane.
##
## Input:  its place in the window; nav, selection, focus and heatMap from the shared state.
## Output: the drawing; the number of rows shown (layoutNavRows), the selected row scrolled into view.
import std/tables
from std/unicode import runeLen
import grid
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import ../state/state, ../model/model
import parts
import gettext_i18n

useDomain "feedmatrix"

proc belowGroup(navIndex: int): bool =
  ## The first row after ⚠ ERRORS / ★ FEATURED / / SEARCH: it gets a line above, so it does not look like part of the group.
  ## Input:  navIndex: index into nav
  ## Output: true: draw the line
  let row = nav[navIndex]
  if navIndex == 0 or row.kind notin {nkFeed, nkFolder} or row.inErrors or row.inFeatured: return false
  let above = nav[navIndex - 1]
  above.kind in {nkErrors, nkFeatured, nkSearches, nkSearch} or above.inErrors or above.inFeatured

proc navUnread(right, y: float32, row: NavRow, color: Color, bold = false) =
  ## The number at the right end of a row.
  ## Input:  right, y: its right edge and top; row: the row; color, bold: how it is drawn
  ## Output: the number drawn, nothing for 0
  if row.unread > 0: textR(right, y, $row.unread, color, bold)

proc foldableRow(x, y, width: float32, indent: int, row: NavRow, color: Color) =
  ## "+ label ------": a folder or group, folded or open.
  ## Input:  x, y, width: the row's place; indent: characters to the right; row: the row; color: of the label
  ## Output: the row drawn, without its number
  let label = ((if row.folded: "+ " else: "- ") & row.label).fit(max(4, int(width / cw) - indent - 8))
  text(x + cw * float32(1 + indent), y, label, color, true)
  let lineX = x + cw * float32(indent + label.runeLen + 2)
  hline(lineX, y + rh / 2, x + width - cw * 7 - lineX, colorLine)

proc feedRow(x, y, width: float32, indent: int, row: NavRow) =
  ## A feed's row: state dot, title, unread count and its stories of the last 24 hours as bars.
  ## Input:  x, y, width: the row's place; indent: characters to the right; row: the row
  ## Output: the row drawn
  dot(x + cw * (1.5 + indent.float32), y + rh / 2, 3, if row.failed: colorBad else: colorGood)
  let barCols = if feedBars: 9 else: 0
  let nameCols = max(4, int(width / cw) - 3 - indent - 4 - barCols)
  text(x + cw * float32(3 + indent), y, row.label.fit(nameCols),
       if row.ranked: colorAccent elif row.unread > 0: colorText else: colorDim)
  navUnread(x + width - cw * (0.5 + barCols.float32), y, row, colorAccent, true)
  if feedBars:
    let counts = heatMap.counts.getOrDefault(row.id)
    sparkBars(x + width - cw * 9, y + 3, cw * 8, rh - 6, counts[grid.Hours - 24 .. ^1], feedColor(row.label))

proc navRow(x, y, width: float32, row: NavRow) =
  ## One row of SOURCES, by its kind.
  ## Input:  x, y, width: the row's place; row: the row
  ## Output: the row drawn
  let right = x + width - cw
  case row.kind
  of nkAll:
    text(x + cw, y, row.label, colorText, true)
    navUnread(right, y, row, colorAccent, true)
  of nkStar, nkLater, nkAlerts:
    text(x + cw, y, row.label, colorStar, true)
    navUnread(right, y, row, colorStar)
  of nkErrors, nkFeatured:   # foldable groups: failed feeds (count = feeds), the most used ones (count = unread)
    let color = if row.kind == nkErrors: colorBad else: colorAccent
    foldableRow(x, y, width, 0, row, color)
    navUnread(right, y, row, color, true)
  of nkSearches:
    foldableRow(x, y, width, 0, row, colorWarn)
    navUnread(right, y, row, colorWarn, true)
  of nkSearch:
    text(x + cw * 3, y, row.label.fit(max(4, int(width / cw) - 10)), if row.unread > 0: colorText else: colorDim)
    navUnread(right, y, row, colorWarn)
  of nkFolder:
    foldableRow(x, y, width, row.depth * 2, row, colorDim)
    navUnread(right, y, row, colorText)
  of nkFeed: feedRow(x, y, width, row.depth * 2, row)

proc drawNav*(x, panelTop, fullWidth, height: float32) =
  ## Draws the SOURCES pane.
  ## Input:  x, panelTop, fullWidth, height: the pane's place
  ## Output: the pane drawn; layoutNavRows, and the selection scrolled into view unless the user scrolled
  let width = fullWidth - 12   # text keeps clear of the scrollbar
  fillRect(x, panelTop, fullWidth, height, colorPanel)
  panelTitle(x, panelTop, width, tr("SOURCES"), focus == pSources)
  layoutNavRows = int((height - rh) / rh)
  if not navFree: ensureNavVisible()
  for navIndex in firstVisibleNavIndex ..< min(nav.len, firstVisibleNavIndex + layoutNavRows):
    let y = panelTop + rh * float32(navIndex - firstVisibleNavIndex + 1)
    if navIndex == selectedNavIndex:
      fillRect(x, y, width, rh, if focus == pSources: colorSelected else: colorSelectedDim)
      fillRect(x, y, 2, rh, colorAccent)
    if belowGroup(navIndex): hline(x + cw, y, width - cw * 2, colorLine)
    navRow(x, y, width, nav[navIndex])
  scrollbar(x + fullWidth, panelTop + rh, layoutNavRows.float32 * rh, layoutNavRows, nav.len, firstVisibleNavIndex, always = true)   # on top of the selection bar
