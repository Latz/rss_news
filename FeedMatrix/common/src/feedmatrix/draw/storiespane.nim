## Draws the STORIES pane: title, column titles, headlines.
##
## Input:  its place in the window; view, selection, order, filter and the row under the mouse from the shared state.
## Output: the drawing; the layoutList... variables and layoutTitleChars, the selected headline scrolled into view.
import std/strutils
from std/unicode import runeLen
import queries/queries
import gfx
from ../../../../../SignalGrid/common/src/types import fit, wrap
import ../state/state, ../model/model
import parts
import gettext_i18n

useDomain "feedmatrix"

proc storiesTitle*(x, panelTop, width: float32) =
  ## The panel title: what is listed, filter and sort, position.
  ## Input:  x, panelTop, width: the row's place
  ## Output: the row drawn
  let title = tr("STORIES")
  panelTitle(x, panelTop, width, title, focus == pStories)
  let infoCol = title.runeLen + 3
  var info = if query.strip().len > 0: tr("search") else: nav[selectedNavIndex].label
  if unreadOnly and query.strip().len == 0: info.add "  [" & tr("unread") & "]"
  if sortCol != scNone: info.add "  [" & tr("by $1", [sortName(sortCol)]) & "]"
  if query.len > 0: info.add "  /" & query
  let countText = (if view.len == 0: "0" else: $(selectedStoryIndex + 1)) & "/" & $view.len & (if moreStories: "+" else: "")
  text(x + cw * infoCol.float32, panelTop, info.fit(max(4, int(width / cw) - infoCol - 2 - countText.len)), colorDim)
  textR(x + width - cw, panelTop, countText, colorDim)

proc storiesColumns*(x, y, width: float32) =
  ## The column titles; the sorted one is lit and has its arrow. headerCol maps clicks on them back.
  ## Input:  x, y, width: the row's place
  ## Output: the row drawn
  fillRect(x, y, width, rh, colorPanel)
  proc colTitle(columnX: float32, column: SortCol, label: string) =
    ## One column title.
    ## Input:  columnX: characters from the left; column: what a click sorts by; label: the text
    ## Output: the title drawn
    let active = sortCol == column
    text(x + cw * columnX, y, label, if active: colorAccent else: colorDimmer, true)
    if active: text(x + cw * (columnX + label.runeLen.float32), y, if sortUp(): "▲" else: "▼", colorAccent, true)
  colTitle(3, scAge, tr("AGE"))   # translators: column title, at most 4 characters
  if showSource(): colTitle(8, scSource, tr("SOURCE"))   # translators: column title, at most 11 characters
  colTitle(titleCol().float32, scTitle, tr("HEADLINE"))

proc storyRowBack*(x, y, width, rowHeight: float32, storyIndex, visibleRow: int, marked = false) =
  ## Selected, marked with `V`, under the mouse, or every second row striped.
  ## Input:  x, y, width, rowHeight: the row's place; storyIndex: index into view; visibleRow: row counted from the first one
  ##         shown; marked: marked with `V`
  ## Output: the background and the divider drawn
  if storyIndex == selectedStoryIndex:
    fillRect(x, y, width, rowHeight, if focus == pStories: colorSelected else: colorSelectedDim)
    fillRect(x, y, 4, rowHeight, colorAccent)
    if focus == pStories:
      hline(x, y, width, colorAccent.withA(0.5))
      hline(x, y + rowHeight - 1, width, colorAccent.withA(0.5))
  elif marked:
    fillRect(x, y, width, rowHeight, colorSelected)
    fillRect(x, y, 4, rowHeight, colorAccent)
  elif visibleRow == hoverRow:
    fillRect(x, y, width, rowHeight, colorHover)
    fillRect(x, y, 2, rowHeight, colorDimmer)
  elif storyIndex mod 2 == 1:
    fillRect(x, y, width, rowHeight, colorStripe)
  if storyIndex != selectedStoryIndex: hline(x + cw, y + rowHeight - 1, width - cw * 2, colorLine)   # thin divider between headlines

proc headline(x, y: float32, title: string, room: int, color: Color, bold: bool) =
  ## One line, or two with wrapHeadlines.
  ## Input:  x, y: its place; title: the text; room: characters that fit in a line; color, bold: how it is drawn
  ## Output: the text drawn
  if not wrapHeadlines:
    text(x, y, title.fit(room), color, bold)
    return
  let lines = wrap(title, room)
  text(x, y, (if lines.len > 0: lines[0] else: ""), color, bold)
  if lines.len > 1: text(x, y + rh, lines[1 .. ^1].join(" ").fit(room), color, bold)

proc storyRow*(x, y: float32, story: StoryRow, lit, withSource: bool, titleX, room: int, now: int64) =
  ## Star, age, source and headline (one or two lines) of a story.
  ## Input:  x, y: the row's place; story: the story; lit: selected and focused; withSource: show the source column; titleX:
  ##         column of the headline; room: characters of a headline line; now: unix time
  ## Output: the row drawn, without its background
  let age = max(0'i64, now - story.published)
  let heatColor = ageHeat(age)
  if story.starred: text(x + cw * 1.8, y, "★", colorStar, true)
  elif story.later > 0: text(x + cw * 1.8, y, "»", colorStar, true)
  fillRect(x + cw * 3, y + 1, cw * 4 - 2, rh - 2, heatColor.withA(if story.read: 0.07 else: 0.2))
  textR(x + cw * 7 - 3, y, ageStr(age), if story.read: lerp(heatColor, colorDim, 0.6) else: heatColor, not story.read)
  if withSource:
    let sourceColor = feedColor(story.feedTitle)
    text(x + cw * 8, y, story.feedTitle.fit(11), if story.read: lerp(sourceColor, colorDim, 0.6) else: sourceColor)
  let textColor = if lit: colorBright elif story.read: colorDim else: colorBright
  let bold = not story.read or lit
  headline(x + cw * titleX.float32, y, story.title, room, textColor, bold)

proc drawStories*(x, panelTop, width, height: float32) =
  ## Draws the STORIES pane.
  ## Input:  x, panelTop, width, height: the pane's place
  ## Output: the pane drawn; layoutListY, layoutListHeight, layoutListRows and layoutTitleChars; the selection scrolled into
  ##         view unless the user scrolled
  fillRect(x, panelTop, width, height, colorBackground)
  storiesTitle(x, panelTop, width)
  storiesColumns(x, panelTop + rh, width)
  layoutListY = panelTop + rh * 2
  layoutListHeight = panelTop + height - layoutListY
  let withSource = showSource()
  let titleX = titleCol()
  let room = max(1, int(width / cw) - titleX - 1)   # wrap() would loop on 0
  layoutTitleChars = room
  if not wrapHeadlines or layoutListRows == 0: layoutListRows = int(layoutListHeight / rh)   # wrapping: last frame's count serves the margin
  if not listFree: ensureVisible()
  let now = nowUnix()
  var y = layoutListY
  var visibleRow = 0
  let marked = markedStories()
  while firstVisibleStoryIndex + visibleRow < view.len:
    let storyIndex = firstVisibleStoryIndex + visibleRow
    let rowHeight = storyH(storyIndex)
    if y + rowHeight > layoutListY + layoutListHeight: break
    storyRowBack(x, y, width, rowHeight, storyIndex, visibleRow, storyIndex in marked)
    let lit = storyIndex == selectedStoryIndex and focus == pStories   # a selected row in an unfocused column shows its read state
    storyRow(x, y, view[storyIndex], lit, withSource, titleX, room, now)
    y += rowHeight
    inc visibleRow
  layoutListRows = max(visibleRow, int((layoutListY + layoutListHeight - y) / rh) + visibleRow)   # rows shown, plus empty room below the list end
  # always shown; total = len + rows lets the last headline scroll out over the top edge
  scrollbar(x + width, layoutListY, layoutListHeight, layoutListRows, view.len + max(1, layoutListRows), firstVisibleStoryIndex, always = true)
