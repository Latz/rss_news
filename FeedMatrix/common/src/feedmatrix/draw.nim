## One frame: top strip, SOURCES, STORIES, READ, status line, help box.
import std/[strutils, times, tables, math, sets]
from std/unicode import runeLen
import queries/queries, grid
import gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win, cmdline
import state, model, readtext, input, undo, pictures
from feedseeker import seekBusy, seekProgress
import gettext_i18n

useDomain "feedmatrix"

const Spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

proc panelTitle*(x, y, width: float32, title: string, focused: bool) =
  fillRect(x, y, width, rh, colorRow)
  text(x + cw, y, title, if focused: colorAccent else: colorDim, true)
  hline(x, y + rh - 1, width, if focused: colorAccent else: colorLine)

proc sparkBars*(x, y, width, height: float32, values: openArray[int], barColor: Color) =
  var tallest = 1
  for value in values: tallest = max(tallest, value)
  let barWidth = width / values.len.float32
  for barIndex, value in values:
    let barHeight = if value == 0: 1'f32 else: max(2'f32, height * value.float32 / tallest.float32)
    fillRect(x + barIndex.float32 * barWidth, y + height - barHeight, max(1'f32, barWidth - 1), barHeight, if value == 0: colorDimmer else: barColor)

proc drawHeader*(width: float32) =
  fillRect(0, 0, width, rh, colorBar)
  text(cw, 0, "FEEDMATRIX", colorAccent, true)
  text(cw * 12, 0, now().format("HH:mm"), colorDim)
  text(cw * 18, 0, "48h", colorDim)
  sparkBars(cw * 22, 3, cw * 24, rh - 6, storiesPerHour, colorHot)
  var unread, bad = 0
  for feed in feedList:
    unread += feed.unread
    if feed.error.len > 0: inc bad
  unreadChanged(unread)   # the taskbar badge, where the platform has one
  var x = cw * 48
  let unreadLabel = tr("UNREAD")
  text(x, 0, unreadLabel, colorDim); text(x + cw * float32(unreadLabel.runeLen + 1), 0, $unread, colorAccent, true)
  x += cw * float32(unreadLabel.runeLen + 1 + ($unread).len + 2)
  let feedsLabel = tr("FEEDS")
  text(x, 0, feedsLabel, colorDim)
  x += cw * float32(feedsLabel.runeLen + 1)
  let good = $(feedList.len - bad) & "/" & $feedList.len
  text(x, 0, good, colorGood, true)
  if bad > 0: text(x + cw * float32(good.len + 1), 0, tr("$1 err", [$bad]), colorBad, true)
  if refreshing: textR(width - cw, 0, (if refreshInfo.len > 0: refreshInfo else: tr("fetching")), colorWarn, true)
  elif epochTime() < daemonShownUntil and daemonFetched + daemonNew > 0:
    textR(width - cw, 0, tr("daemon: $1 fetched, $2 new", [$daemonFetched, $daemonNew]), colorWarn, true)
  elif feedStatus.len > 0: textR(width - cw, 0, feedStatus.fit(max(10, int((width - cw * 70) / cw))), colorDim)
  hline(0, rh - 1, width, colorLine)

proc scrollbar*(x, top, listHeight: float32, rows, total, pos: int, always = false, wide = false) =
  ## A thumb at the right edge `x` when `total` lines do not fit in `rows`; `pos` = first line shown.
  ## `always`: a wide, grabbable bar with a track, shown even when everything fits.
  if rows <= 0 or (total <= rows and not always): return
  let thumbHeight = max(8'f32, listHeight * rows.float32 / float32(max(total, rows)))
  let thumbY = top + (listHeight - thumbHeight) * pos.float32 / float32(max(1, total - rows))
  if always or wide:
    fillRect(x - 8, top, 6, listHeight, colorDimmer.withA(0.15))
    fillRect(x - 8, thumbY, 6, thumbHeight, colorDimmer)
  else: fillRect(x - 3, thumbY, 2, thumbHeight, colorDimmer)

proc belowGroup(navIndex: int): bool =
  ## The first row after ⚠ ERRORS / ★ FEATURED: it gets a line above, so it does not look like part of the group.
  let row = nav[navIndex]
  if navIndex == 0 or row.kind notin {nkFeed, nkFolder} or row.inErrors or row.inFeatured: return false
  let above = nav[navIndex - 1]
  above.kind in {nkErrors, nkFeatured} or above.inErrors or above.inFeatured

proc navUnread(right, y: float32, row: NavRow, color: Color, bold = false) =
  if row.unread > 0: textR(right, y, $row.unread, color, bold)

proc foldableRow(x, y, width: float32, indent: int, row: NavRow, color: Color) =
  ## "+ label ------": a folder or group, folded or open.
  let label = ((if row.folded: "+ " else: "- ") & row.label).fit(max(4, int(width / cw) - indent - 8))
  text(x + cw * float32(1 + indent), y, label, color, true)
  let lineX = x + cw * float32(indent + label.runeLen + 2)
  hline(lineX, y + rh / 2, x + width - cw * 7 - lineX, colorLine)

proc feedRow(x, y, width: float32, indent: int, row: NavRow) =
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
  let right = x + width - cw
  case row.kind
  of nkAll:
    text(x + cw, y, row.label, colorText, true)
    navUnread(right, y, row, colorAccent, true)
  of nkStar, nkLater:
    text(x + cw, y, row.label, colorStar, true)
    navUnread(right, y, row, colorStar)
  of nkErrors, nkFeatured:   # foldable groups: failed feeds (count = feeds), the most used ones (count = unread)
    let color = if row.kind == nkErrors: colorBad else: colorAccent
    foldableRow(x, y, width, 0, row, color)
    navUnread(right, y, row, color, true)
  of nkFolder:
    foldableRow(x, y, width, row.depth * 2, row, colorDim)
    navUnread(right, y, row, colorText)
  of nkFeed: feedRow(x, y, width, row.depth * 2, row)

proc drawNav*(x, panelTop, fullWidth, height: float32) =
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

proc storiesTitle*(x, panelTop, width: float32) =
  ## The panel title: what is listed, filter and sort, position.
  let title = tr("STORIES")
  panelTitle(x, panelTop, width, title, focus == pStories)
  let infoCol = title.runeLen + 3
  var info = if query.strip().len > 0: tr("search") else: nav[selectedNavIndex].label
  if unreadOnly and query.strip().len == 0: info.add "  [" & tr("unread") & "]"
  if sortCol != scNone: info.add "  [" & tr("by $1", [sortName(sortCol)]) & "]"
  if query.len > 0: info.add "  /" & query
  let countText = (if view.len == 0: "0" else: $(selectedStoryIndex + 1)) & "/" & $view.len
  text(x + cw * infoCol.float32, panelTop, info.fit(max(4, int(width / cw) - infoCol - 2 - countText.len)), colorDim)
  textR(x + width - cw, panelTop, countText, colorDim)

proc storiesColumns*(x, y, width: float32) =
  ## The column titles; the sorted one is lit and has its arrow. headerCol maps clicks on them back.
  fillRect(x, y, width, rh, colorPanel)
  proc colTitle(columnX: float32, column: SortCol, label: string) =
    let active = sortCol == column
    text(x + cw * columnX, y, label, if active: colorAccent else: colorDimmer, true)
    if active: text(x + cw * (columnX + label.runeLen.float32), y, if sortUp(): "▲" else: "▼", colorAccent, true)
  colTitle(3, scAge, tr("AGE"))   # translators: column title, at most 4 characters
  if showSource(): colTitle(8, scSource, tr("SOURCE"))   # translators: column title, at most 11 characters
  colTitle(titleCol().float32, scTitle, tr("HEADLINE"))

proc storyRowBack*(x, y, width, rowHeight: float32, storyIndex, visibleRow: int, marked = false) =
  ## Selected, marked with `V`, under the mouse, or every second row striped.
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
  if not wrapHeadlines:
    text(x, y, title.fit(room), color, bold)
    return
  let lines = wrap(title, room)
  text(x, y, (if lines.len > 0: lines[0] else: ""), color, bold)
  if lines.len > 1: text(x, y + rh, lines[1 .. ^1].join(" ").fit(room), color, bold)

proc storyRow*(x, y: float32, story: StoryRow, lit, withSource: bool, titleX, room: int, now: int64) =
  ## Star, age, source and headline (one or two lines) of a story.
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

proc markBar(x, y: float32, lineIndex: int) =
  ## The background of the marked part of a READ line.
  let (markStart, markEnd) = (min(markFrom, markTo), max(markFrom, markTo))
  let line = readWrapped[lineIndex]
  if markStart == markEnd or lineIndex notin markStart.row .. markEnd.row or line.picture.len > 0: return
  let fromCol = if lineIndex == markStart.row: markStart.col else: 0
  let toCol = if lineIndex == markEnd.row: markEnd.col else: lineCells(line).runeLen
  if toCol > fromCol: fillRect(x + cw * float32(fromCol), y, cw * float32(toCol - fromCol), rh, colorSelected)

proc readLine(x, y: float32, cols: int, line: RLine) =
  if line.picture.len > 0: drawBitmap(bitmapFor(line.picture), x, y, line.pictureW, line.pictureH)
  elif line.key.len > 0:
    text(x, y, line.key, colorDimmer, true)
    text(x + cw * KeyCols, y, line.text.fit(cols - KeyCols), line.color, line.bold)
  else: styledText(x, y, line.text, line.color, line.bold)

proc drawRead*(x, panelTop, width, height: float32) =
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

proc aboutLines(): seq[string] = @[
  "FeedMatrix",
  "",
  tr("  A dense, keyboard-first RSS reader built for"),
  tr("  information junkies and terminal minimalists."),
  "",
  tr("  ?  keys      :help  commands      any key  close")]

# translators: in the help the spaces align the columns; keys and :commands stay as they are
proc helpLines(): seq[string] = @[
  tr("MOVE (every pane)"),
  tr("  j k  arrows      line          gg G  Home End     first / last      5j  12G  counted moves"),
  tr("  Space S-Space    page (PgDn PgUp)    Ctrl-d Ctrl-u  half page    H M L  top / middle / bottom headline"),
  tr("  Ctrl-e Ctrl-y    scroll READ   in READ, Space at the end of the text: the next unread story"),
  "", tr("PANES AND SOURCES"),
  tr("  h l / Tab S-Tab  focus sources <-> stories <-> read     Alt-1 2 3  straight to one"),
  tr("  J K              next / previous source      n N  next / previous unread"),
  tr("  Ctrl-o Backspace  Ctrl-i     back / forth through the sources you read"),
  tr("  z  Z             close / open the folder (+ = closed)  /  all folders"),
  tr("  ★ FEATURED       with \"rank feeds\" on: the top 10 by use per story of the last 30 days, also in their folder; ⚠ ERRORS: failed feeds"),
  "", tr("READ STATE (small letter: the selection, capital: the bigger thing)"),
  tr("  r                toggle read            R  the whole source read     <N>R  everything older than N days"),
  tr("  s  x             star / read later      S  X  their views"),
  tr("  V  5r 5s 5x      mark a range of headlines (moves extend it) / the next 5: r s x act on all"),
  tr("  Enter  o         open in browser (marks read)     <N>o  link [N] of the READ text"),
  tr("  Ctrl-z           the last 100 changes (read, star, later, feeds): choose one to undo"),
  "", tr("VIEW"),
  tr("  u  e  p          unread only / hide feeds and folders without unread / the READ pane"),
  tr("  t  T             next order (time, age, source, headline) / reverse it; or click a column title"),
  tr("  i  :images on|off  pictures in READ for this feed     :images all on|off  for every feed"),
  tr("  v  :view auto|feed|text|story  what READ shows of this feed   :view default <view>  for all others"),
  tr("  + -  Ctrl-0      font size / default      F9  row spacing (:layout <name>)      F11  mouse mode      ,  settings"),
  "", tr("COPY"),
  tr("  y  Ctrl-c        copy link; in READ the marked text       drag in READ  mark text"),
  tr("  V in READ        mark lines: j/k gg G extend, y / Ctrl-c copy, Esc ends"),
  "", tr("FEEDS"),
  tr("  F5  Ctrl-r       refresh       F2  Del  in SOURCES: rename (:ren) / delete the feed or folder (asks)"),
  tr("  menu key Shift-F10  in SOURCES: the feed's menu   in windows: Tab / arrows move, Space / Enter press, Ctrl-Enter OK"),
  "", tr("COMMAND LINE"),
  tr("  /text  Ctrl-f    full-text search (Esc clears)      Up Down  earlier lines   Ctrl-w Ctrl-u  delete word / line"),
  tr("  :add <url|website> [folder]   :del [<name>]   :folder <name>   :ren [<old>] <new>   :mv <feed> <folder>   :stats [<name>]   :import <file.opml>"),
  tr("  Tab completes a command (its rest shown dimmed once it is the one) and a feed name after :ren / :del / :stats / :go (shown dimmed from 3 letters on)"),
  tr("  Tab on a feed or folder name that fits several: a window to choose the one (j/k, Enter takes it, Esc back)"),
  tr("  :go <name>  feed, folder, category (Tab)     :export <file.opml>   :log  the fetch log"),
  tr("  :site [<name>]  the feed's website   :stale [days]  feeds without a story for 90 days   :mute <word>  :unmute <word>  hide headlines"),
  tr("  :font [name] N   :theme [name]   :language [name]   :read   :refresh   :settings [name] [value] (Tab lists them)   :q"),
  "", tr("  ? F1  this help      Esc closes it")]

proc drawHelp*(width, height: float32) =
  let lines = if helpAbout: aboutLines() else: helpLines()
  var cols = 0
  for line in lines: cols = max(cols, line.runeLen)
  cols = min(cols + 3, max(20, int(width / cw)))
  let boxWidth = cw * float32(cols)
  let boxHeight = rh * float32(lines.len + 2)
  let x = max(0'f32, (width - boxWidth) / 2)
  let y = max(0'f32, (height - boxHeight) / 2)
  fillRect(x - 2, y - 2, boxWidth + 4, boxHeight + 4, colorAccent)
  fillRect(x, y, boxWidth, boxHeight, colorBar)
  for helpIndex, line in lines:
    let head = line.len > 0 and line[0] != ' '
    text(x + cw, y + rh * float32(helpIndex + 1), line, if head: colorAccent else: colorText, head)

proc menuBox*(width, height: float32): tuple[x, y, w, h: float32, cols: int] =
  ## A feed's right-click menu: right of the mouse, as wide as its longest line, kept inside the window.
  result.cols = pickerSite.runeLen
  for entry in picker: result.cols = max(result.cols, entry.title.runeLen)
  result.cols = min(result.cols + 2, max(4, int(width / cw) - 1))
  result.w = cw * float32(result.cols)
  result.h = rh * float32(picker.len + 2)
  result.x = max(2'f32, min(pickerMenuX + cw, width - result.w - 2))
  result.y = max(2'f32, min(pickerMenuY, height - result.h - 2))

proc pickerTitle(): string =
  if pickerMenu.len > 0: pickerSite
  elif pickerFill.len > 0: tr("WHICH ONE: $1", [pickerSite])
  elif pickerGo: tr("STALE: $1", [pickerSite])
  else: tr("FEEDS ON $1", [pickerSite])

proc pickerHint(): string =
  if pickerFill.len > 0: tr("j/k choose   Enter or click take   Esc back")
  elif pickerGo: tr("j/k choose   Enter or click go there   Esc cancel")
  else: tr("j/k choose   Enter or click add   Esc cancel")

proc drawPicker*(width, height: float32) =
  ## :add found several feeds: one line each (feed title, kind, address), the chosen one highlighted.
  ## Also the name choice of Tab, :stale and a feed's right-click menu.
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
  let naming = pickerFill.len > 0   # Tab: which of the names fitting the typed one
  text(x + cw, y, pickerTitle().fit(cols - 2), colorAccent, true)
  (pickerX, pickerY, pickerWidth, pickerTop, pickerRows) = (x, y + rh * 1.5, boxWidth, top, rows)
  for visibleRow in 0 ..< rows:
    let pickerIndex = top + visibleRow
    let feed = picker[pickerIndex]
    let rowY = y + rh * (float32(visibleRow) + 1.5)
    if pickerIndex == pickerSel:
      fillRect(x, rowY, boxWidth, rh, colorSelected)
      fillRect(x, rowY, 3, rh, colorAccent)
    if naming or pickerMenu.len > 0:
      text(x + cw, rowY, feed.title.fit(cols - 2), colorBright, pickerIndex == pickerSel)
      continue
    let name = (if feed.title.len > 0: feed.title elif feed.linkTitle.len > 0: feed.linkTitle else: tr("(no title)"))
    let nameCols = min(36, cols div 3)
    text(x + cw, rowY, name.fit(nameCols), colorBright, pickerIndex == pickerSel)
    text(x + cw * float32(nameCols + 2), rowY, feed.kind, colorDim)
    text(x + cw * float32(nameCols + 7), rowY, feed.url.fit(max(4, cols - nameCols - 8)), colorText)
  if pickerMenu.len > 0: return   # no key hint: it would set the menu's width
  text(x + cw, y + rh * (float32(rows) + 2.5), pickerHint(), colorDim)

proc drawUndo*(width, height: float32) =
  ## Ctrl-z: the last changes, newest first; Enter takes the chosen one back (only that one).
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

proc hostEnd*(url: string): int =
  ## Where scheme and host of an address end ("https://example.org" of "https://example.org/a"), 0 = no scheme.
  let scheme = url.find("://")
  if scheme < 0: return 0
  result = url.find('/', scheme + 3)
  if result < 0: result = url.len

proc linkLine(x, y: float32, room, linkNumber: int, before, after: string) =
  ## Link `linkNumber`'s address like a browser's status bar: the host lit, so it shows where the link really goes.
  let url = shownLinks[linkNumber - 1]
  let shown = url.fit(max(4, room - before.runeLen - after.runeLen))
  let head = if shown.startsWith(url[0 ..< hostEnd(url)]): url[0 ..< hostEnd(url)] else: ""
  text(x, y, before, colorText)
  let urlX = x + cw * float32(before.runeLen)
  text(urlX, y, head, colorBright, true)
  text(urlX + cw * float32(head.runeLen), y, shown[head.len .. ^1], colorDim)
  text(urlX + cw * float32(shown.runeLen), y, after, colorDimmer)

proc commandHints(x, y: float32) =
  ## Behind the typed command, dimmed: how it goes on and which others fit.
  let rest = suggestion(commandText, feedTitles, folderNames)
  let found = matches(commandText, feedTitles, folderNames)
  var others = ""
  if found.len > 1: others = "     " & found[0 ..< min(found.len, 12)].join("  |  ")
  if found.len > 12: others.add "  +" & $(found.len - 12)
  if choices(commandText, feedTitles, folderNames).names.len > 1: others.add "     " & tr("Tab: choose")
  if rest.len + others.len > 0: text(x, y, rest & others, lerp(colorBright, colorBackground, 0.45))

proc ageStatusMessage() =
  ## A new message is shown MessageSecs, then the line is free again; the delete question stays.
  if statusMessage != statusSeen:
    statusSeen = statusMessage
    statusAt = epochTime()
    if statusMessage.len > 0: setTimer(MessageTimer, int(MessageSecs * 1000) + 50)
  if statusMessage.len > 0 and deleting.kind == nkAll and epochTime() - statusAt >= MessageSecs:
    statusMessage = ""   # cleared, so the same message once more counts as new
    statusSeen = ""

proc seekText(): string =
  let (done, total) = seekProgress()
  let pct = min(99, done * 100 div max(1, total))   # 100 % only once the result is in
  Spinner[int(epochTime() * 10) mod Spinner.len] & " " & tr("looking for feeds on $1  $2 %", [seekSite, $pct])

proc visualText(): string =
  ## What `V` has marked: headlines or lines of READ.
  if storyMarkId != 0:
    let count = markedStories().len
    return trn("VISUAL: $1 story   j/k extend   r read   s star   x later   Esc ends", "VISUAL: $1 stories   j/k extend   r read   s star   x later   Esc ends", count, count)
  let marked = markedText()
  tr("LINES: $1 words, $2 characters   j/k extend   y copies   Esc ends", [$marked.splitWhitespace.len, $marked.runeLen])

proc idleText(): (string, Color) =
  ## Nothing to report: what is under the mouse or marked, else the most used keys.
  if hoverText.len > 0: return (hoverText, colorText)
  if markFrom != markTo:
    let marked = markedText()
    return (tr("marked: $1 words, $2 characters   Ctrl-c copies", [$marked.splitWhitespace.len, $marked.runeLen]), colorText)
  if mouseMode: return (tr("click a headline to read it, double click opens it   right click a feed: menu   F11 / click the chip: keyboard mode"), colorDimmer)
  (tr("? help   j/k move   Enter open   / search   : command   F5 refresh   , settings   F11 mouse mode"), colorDimmer)

proc normalStatus(x, y: float32, room: int) =
  ## The status line of normal mode: the first of these that applies.
  let hovering = hoverLink in 1 .. shownLinks.len or hoverText.len > 0
  if seekBusy(): text(x, y, seekText().fit(room), colorWarn, true)
  elif deleting.kind != nkAll: text(x, y, statusMessage.fit(room), colorHot, true)   # the delete question stays
  elif focus == pRead and pending.count in 1 .. shownLinks.len and shownLinks[pending.count - 1].len > 0:   # "3" typed: where 3o goes
    linkLine(x, y, room, pending.count, tr("link $1: ", [$pending.count]), tr("   o opens"))
  elif storyMarkId != 0 or lineMark: text(x, y, visualText().fit(room), colorText)
  elif statusMessage.len > 0 and not (hovering and hoverAt > statusAt): text(x, y, statusMessage.fit(room), colorText)
  elif hoverLink in 1 .. shownLinks.len: linkLine(x, y, room, hoverLink, "", "   " & $hoverLink & "o")
  else:
    let (line, color) = idleText()
    text(x, y, line.fit(room), color)

proc drawStatus*(y, width: float32) =
  fillRect(0, y, width, rh, colorBar)
  hline(0, y, width, colorLine)
  let (label, modeColor) = case mode
    of mNormal: (" " & tr("NORMAL") & " ", colorAccent)
    of mSearch: (" " & tr("SEARCH") & " ", colorWarn)
    of mCmd: (" " & tr("COMMAND") & " ", colorHot)
  fillRect(0, y + 1, cw * float32(label.runeLen), rh - 1, modeColor)
  text(0, y, label, colorBackground, true)
  buttons.add Button(x: 0, y: y, w: cw * float32(label.runeLen), h: rh, key: ModeKey, label: tr("keyboard / mouse mode"))   # a click on the chip switches keyboard / mouse mode
  let x = cw * float32(label.runeLen + 1)
  case mode
  of mSearch:
    text(x, y, "/" & query, colorBright)
    fillRect(x + cw * float32(query.runeLen + 1), y + 3, cw * 0.6, rh - 6, colorBright)
  of mCmd:
    text(x, y, ":" & commandText, colorBright)
    commandHints(x + cw * float32(commandText.runeLen + 1), y)
    fillRect(x + cw * float32(commandText.runeLen + 1), y + 3, cw * 0.6, rh - 6, colorBright)
  of mNormal:
    ageStatusMessage()
    normalStatus(x, y, max(10, int((width - x) / cw) - 8))
    let typed = (if pending.count > 0: $pending.count else: "") & (if pending.gTyped: "g" else: "")
    if typed.len > 0: textR(width - cw, y, typed, colorWarn, true)

# mouse mode, like the toolbars of other Windows readers: program-wide actions above, below each pane its own
proc topButtons(): seq[(string, char)] =
  @[(tr("Refresh"), RefreshKey), (tr("Search"), '/'), (tr("Unread only"), 'u'), (tr("Undo"), UndoKey), (tr("Settings"), ','), (tr("Help"), '?')]
proc sourceButtons(): seq[(string, char)] =
  @[(tr("+ Add"), AddKey), (tr("Delete"), DelKey), (tr("Mark read"), 'R')]
proc storyButtons(): seq[(string, char)] =
  @[(tr("▲ Prev"), 'k'), (tr("▼ Next"), 'j'), (tr("◀ Unread"), 'N'), (tr("Unread ▶"), 'n'), (tr("✓ Read"), 'r'), (tr("★ Star"), 's'),
    (tr("» Later"), 'x')]
proc readButtons(): seq[(string, char)] =
  # translators: "View " becomes the name of the view (Auto, Feed, Text, Story): at least 5 characters, fill up with spaces
  let viewLabel = tr("View ")
  @[(viewLabel, 'v'), (tr("Open in browser"), 'o'), (tr("Copy link"), 'y'), (tr("Pictures"), 'i')]

proc barHeight*(): float32 = (if mouseMode and density < 2: round(rh * 1.7) else: 0'f32)   # dense / insane: no button bars (F11 and the keys still work)

proc buttonLit(key: char): bool =
  ## Switches show their state.
  case key
  of 'u': unreadOnly
  of 's': selectedStoryIndex < view.len and view[selectedStoryIndex].starred
  of 'x': selectedStoryIndex < view.len and view[selectedStoryIndex].later > 0
  of 'r': selectedStoryIndex < view.len and view[selectedStoryIndex].read
  of 'i': readFor != 0 and picturesOn(readRow.feedId)
  of '/': mode == mSearch
  else: false

proc button(x, y: float32, label: string, key: char): float32 =
  ## Draws one button of a bar at `y`, records it for the mouse; returns its width.
  # the view button is as wide as its item "View " (5, like "Story") and shows the feed's view: the buttons after it stay put
  let width = cw * float32(label.runeLen + 2)
  let label = if key == 'v' and readFor != 0: ($viewOf(readRow.feedId)).capitalizeAscii else: label.strip()
  let height = barHeight() - 8
  let lit = buttonLit(key)
  fillRect(x, y + 4, width, height, if lit: colorSelected elif buttons.len == hoverButton: colorHover else: colorPanel)
  strokeRect(x, y + 4, width, height, if lit or buttons.len == hoverButton: colorAccent else: colorLine)
  text(x + (width - cw * float32(label.runeLen)) / 2, y + (barHeight() - rh) / 2, label, if lit: colorAccent else: colorText, lit)
  buttons.add Button(x: x, y: y + 4, w: width, h: height, key: key, label: (if key == 'v': tr("View: $1", [label]) else: label))
  width

proc buttonBar(left, y, width: float32, items: openArray[(string, char)], rightLabel = "", rightKey = '\0') =
  ## A row of buttons from `left`; those that do not fit in `width` are left out. `rightLabel`: one more at the right end.
  fillRect(left, y, width, barHeight(), colorBar)
  hline(left, y + barHeight() - 1, width, colorLine)
  if left > 0: vline(left, y, barHeight(), colorLine)   # continues the pane border
  var right = left + width
  if rightLabel.len > 0:
    right -= cw * float32(rightLabel.runeLen + 2) + cw * 0.5
    discard button(right, y, rightLabel, rightKey)
  var x = left + cw * 0.5
  for (label, key) in items:
    if x + cw * float32(label.runeLen + 2) > right - cw: break
    x += button(x, y, label, key) + cw * 0.5

proc buttonAt*(mouseX, mouseY: float32): int =
  ## Index into `buttons` under the mouse, -1 = none.
  for index, b in buttons:
    if mouseX >= b.x and mouseX < b.x + b.w and mouseY >= b.y and mouseY < b.y + b.h: return index
  -1

proc chromeHeight*(): float32 =
  ## The header row on top and the status line at the bottom: dense and insane have neither (the status line shows over the panes
  ## only while / or : is typed).
  if density >= 2: 0'f32 else: rh

proc layoutPanes*(width: float32) =
  ## The widths of SOURCES, STORIES and READ for a window `width` wide (narrow windows drop SOURCES, then READ),
  ## kept in the ly* variables for the mouse.
  let cols = width / cw
  let navWidth = if cols >= 70: floor(cw * navCols.float32) else: 0'f32
  # at least 30 characters stay for the stories, however wide the other panes are set
  let readWidth = if showRead and cols >= 110: floor(min((width - navWidth) * readPct.float32 / 100, width - navWidth - cw * 30)) else: 0'f32
  layoutWidth = width
  layoutNavWidth = navWidth
  layoutStoriesX = navWidth
  layoutStoriesWidth = width - navWidth - readWidth
  layoutReadX = width - readWidth
  layoutTopY = chromeHeight() + barHeight()

proc buttonBars(width, panelBottom: float32) =
  ## Mouse mode: the bar on top and the one below each pane.
  let navWidth = layoutNavWidth
  let readWidth = width - layoutReadX
  buttonBar(0, chromeHeight(), width, topButtons(), tr("Keyboard mode"), ModeKey)
  # a hidden pane's buttons move under STORIES
  var storyItems = storyButtons()
  if navWidth == 0: storyItems = sourceButtons() & storyItems
  if readWidth == 0: storyItems.add readButtons()
  if navWidth > 0: buttonBar(0, panelBottom, navWidth, sourceButtons())
  buttonBar(navWidth, panelBottom, layoutStoriesWidth, storyItems)
  if readWidth > 0: buttonBar(layoutReadX, panelBottom, readWidth, readButtons())
  hline(0, panelBottom, width, colorLine)

proc drawOverlay(width, height: float32) =
  if showHelp: drawHelp(width, height)
  elif picker.len > 0: drawPicker(width, height)
  elif undoOpen: drawUndo(width, height)

proc render*() =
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
