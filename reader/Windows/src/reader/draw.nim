## One frame: top strip, SOURCES, STORIES, READ, status line, help box.
import std/[strutils, times, tables, math]
from std/unicode import runeLen
import queries, grid
import ../../../../SignalGrid/Windows/src/gfx
from ../../../../SignalGrid/common/src/types import fit, wrap
import win, cmdline
import state, model, readtext, input
from feedseeker import seekBusy, seekProgress

const Spinner = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

proc panelTitle*(x, y, w: float32, title: string, focused: bool) =
  fillRect(x, y, w, rh, cRow)
  text(x + cw, y, title, if focused: cAccent else: cDim, true)
  hline(x, y + rh - 1, w, if focused: cAccent else: cLine)

proc sparkBars*(x, y, w, h: float32, vals: openArray[int], c: Color) =
  var top = 1
  for v in vals: top = max(top, v)
  let barWidth = w / vals.len.float32
  for i, v in vals:
    let barHeight = if v == 0: 1'f32 else: max(2'f32, h * v.float32 / top.float32)
    fillRect(x + i.float32 * barWidth, y + h - barHeight, max(1'f32, barWidth - 1), barHeight, if v == 0: cDimmer else: c)

proc drawHeader*(w: float32) =
  fillRect(0, 0, w, rh, cBar)
  text(cw, 0, "READER", cAccent, true)
  text(cw * 9, 0, now().format("HH:mm"), cDim)
  text(cw * 16, 0, "48h", cDim)
  sparkBars(cw * 20, 3, cw * 24, rh - 6, gspark, cHot)
  var unread, bad = 0
  for f in feedList:
    unread += f.unread
    if f.error.len > 0: inc bad
  var x = cw * 46
  text(x, 0, "UNREAD", cDim); text(x + cw * 7, 0, $unread, cAccent, true)
  x += cw * float32(7 + ($unread).len + 2)
  text(x, 0, "FEEDS", cDim)
  let good = $(feedList.len - bad) & "/" & $feedList.len
  text(x + cw * 6, 0, good, cGood, true)
  if bad > 0: text(x + cw * float32(6 + good.len + 1), 0, $bad & " err", cBad, true)
  if refreshing: textR(w - cw, 0, (if refreshInfo.len > 0: refreshInfo else: "fetching"), cWarn, true)
  elif feedStatus.len > 0: textR(w - cw, 0, feedStatus.fit(max(10, int((w - cw * 70) / cw))), cDim)
  hline(0, rh - 1, w, cLine)

proc drawNav*(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "SOURCES", focus == pSources)
  lyNavRows = int((h - rh) / rh)
  if not navFree: ensureNavVisible()
  let cols = int(w / cw)
  for r in 0 ..< lyNavRows:
    let i = navTop + r
    if i >= nav.len: break
    let y = y0 + rh * float32(r + 1)
    let row = nav[i]
    if i == navSel:
      fillRect(x, y, w, rh, if focus == pSources: cSel else: cSelDim)
      fillRect(x, y, 2, rh, cAccent)
    let indent = float32(row.depth * 2)
    case row.kind
    of nkAll:
      text(x + cw, y, "ALL", cText, true)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cAccent, true)
    of nkStar:
      text(x + cw, y, row.label, cStar, true)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cStar)
    of nkFolder:
      let label = ((if row.folded: "+ " else: "") & row.label).fit(max(4, cols - int(indent) - 8))
      text(x + cw * (1 + indent), y, label, cDim, true)
      let lineX = x + cw * (indent + float32(label.runeLen) + 2)
      hline(lineX, y + rh / 2, x + w - cw * 7 - lineX, cLine)
      if row.unread > 0: textR(x + w - cw, y, $row.unread, cText)
    of nkFeed:
      dot(x + cw * (1.5 + indent), y + rh / 2, 3, if row.failed: cBad else: cGood)
      let barCols = if feedBars: 9 else: 0
      let nameCols = max(4, cols - 3 - int(indent) - 4 - barCols)
      text(x + cw * (3 + indent), y, row.label.fit(nameCols), if row.unread > 0: cText else: cDim)
      if row.unread > 0: textR(x + w - cw * (0.5 + barCols.float32), y, $row.unread, cAccent, true)
      if feedBars:
        let counts = heatMap.counts.getOrDefault(row.id)
        sparkBars(x + w - cw * 9, y + 3, cw * 8, rh - 6, counts[grid.Hours - 24 .. ^1], feedColor(row.label))

proc scrollbar*(x, top, listH: float32, rows, total, pos: int, always = false) =
  ## A thumb at the right edge `x` when `total` lines do not fit in `rows`; `pos` = first line shown.
  ## `always`: a wide, grabbable bar with a track, shown even when everything fits.
  if rows <= 0 or (total <= rows and not always): return
  let thumbHeight = max(8'f32, listH * rows.float32 / float32(max(total, rows)))
  let ty = top + (listH - thumbHeight) * pos.float32 / float32(max(1, total - rows))
  if always:
    fillRect(x - 8, top, 6, listH, cDimmer.withA(0.15))
    fillRect(x - 8, ty, 6, thumbHeight, cDimmer)
  else: fillRect(x - 3, ty, 2, thumbHeight, cDimmer)

proc storiesTitle*(x, y0, w: float32) =
  ## The panel title: what is listed, filter and sort, position.
  panelTitle(x, y0, w, "STORIES", focus == pStories)
  var info = if query.strip().len > 0: "search" else: nav[navSel].label
  if unreadOnly and query.strip().len == 0: info.add "  [unread]"
  if sortCol != scNone: info.add "  [by " & sortName(sortCol) & "]"
  if query.len > 0: info.add "  /" & query
  let countText = (if view.len == 0: "0" else: $(selPos + 1)) & "/" & $view.len
  text(x + cw * 10, y0, info.fit(max(4, int(w / cw) - 12 - countText.len)), cDim)
  textR(x + w - cw, y0, countText, cDim)

proc storiesColumns*(x, y, w: float32) =
  ## The column titles; the sorted one is lit and has its arrow. headerCol maps clicks on them back.
  fillRect(x, y, w, rh, cPanel)
  proc colTitle(cx: float32, c: SortCol, label: string) =
    let active = sortCol == c
    text(x + cw * cx, y, label, if active: cAccent else: cDimmer, true)
    if active: text(x + cw * (cx + label.runeLen.float32), y, if sortUp(): "▲" else: "▼", cAccent, true)
  colTitle(3, scAge, "AGE")
  if showSource(): colTitle(9, scSource, "SOURCE")
  colTitle(titleCol().float32, scTitle, "HEADLINE")

proc storyRowBack*(x, y, w, rowH: float32, p, r: int) =
  ## Selected, under the mouse, or every second row striped.
  if p == selPos:
    fillRect(x, y, w, rowH, if focus == pStories: cSel else: cSelDim)
    fillRect(x, y, 4, rowH, cAccent)
    if focus == pStories:
      hline(x, y, w, cAccent.withA(0.5))
      hline(x, y + rowH - 1, w, cAccent.withA(0.5))
  elif r == hoverRow:
    fillRect(x, y, w, rowH, cHover)
    fillRect(x, y, 2, rowH, cDimmer)
  elif p mod 2 == 1:
    fillRect(x, y, w, rowH, cStripe)
  if p != selPos: hline(x + cw, y + rowH - 1, w - cw * 2, cLine)   # thin divider between headlines

proc storyRow*(x, y: float32, story: StoryRow, lit, withSource: bool, titleX, room: int, now: int64) =
  ## Read dot, star, age, source and headline (one or two lines) of a story.
  let age = max(0'i64, now - story.published)
  let heatColor = ageHeat(age)
  if not story.read: dot(x + cw * 1, y + rh / 2, 3, cAccent)
  if story.starred: text(x + cw * 1.8, y, "★", cStar, true)
  fillRect(x + cw * 3, y + 1, cw * 5 - 2, rh - 2, heatColor.withA(if story.read: 0.07 else: 0.2))
  textR(x + cw * 8 - 3, y, ageStr(age), if story.read: lerp(heatColor, cDim, 0.6) else: heatColor, not story.read)
  if withSource:
    let fc = feedColor(story.feedTitle)
    text(x + cw * 9, y, story.feedTitle.fit(11), if story.read: lerp(fc, cDim, 0.6) else: fc)
  let textColor = if lit: cBright elif story.read: cDim else: cBright
  let bold = not story.read or lit
  let tx = x + cw * titleX.float32
  if wrapHeadlines:
    let lines = wrap(story.title, room)
    text(tx, y, (if lines.len > 0: lines[0] else: ""), textColor, bold)
    if lines.len > 1: text(tx, y + rh, lines[1 .. ^1].join(" ").fit(room), textColor, bold)
  else:
    text(tx, y, story.title.fit(room), textColor, bold)

proc drawStories*(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cBg)
  storiesTitle(x, y0, w)
  storiesColumns(x, y0 + rh, w)
  lyListY = y0 + rh * 2
  lyListH = y0 + h - lyListY
  let withSource = showSource()
  let titleX = titleCol()
  let room = max(1, int(w / cw) - titleX - 1)   # wrap() would loop on 0
  lyTitleRoom = room
  if not wrapHeadlines or lyListRows == 0: lyListRows = int(lyListH / rh)   # wrapping: last frame's count serves the margin
  if not listFree: ensureVisible()
  let now = nowUnix()
  var y = lyListY
  var r = 0
  while topPos + r < view.len:
    let p = topPos + r
    let rowH = storyH(p)
    if y + rowH > lyListY + lyListH: break
    storyRowBack(x, y, w, rowH, p, r)
    let lit = p == selPos and focus == pStories   # a selected row in an unfocused column shows its read state
    storyRow(x, y, view[p], lit, withSource, titleX, room, now)
    y += rowH
    inc r
  lyListRows = max(r, int((lyListY + lyListH - y) / rh) + r)   # rows shown, plus empty room below the list end
  # always shown; total = len + rows lets the last headline scroll out over the top edge
  scrollbar(x + w, lyListY, lyListH, lyListRows, view.len + max(1, lyListRows), topPos, always = true)

proc drawRead*(x, y0, w, h: float32) =
  fillRect(x, y0, w, h, cPanel)
  panelTitle(x, y0, w, "READ", focus == pRead)
  lyReadRows = max(1, int((h - rh * 1.5) / rh))
  if readFor == 0:
    text(x + cw, y0 + rh * 2, "no story selected", cDimmer)
    return
  let cols = max(10, int(w / cw) - 3)
  let key = $readFor & "|" & $cols & "|" & $full.len & "|" & $loading & "|" & $pageText
  if key != readKey:
    buildReadLines(cols)
    readKey = key
  readTop = clamp(readTop, 0, readMax())
  textR(x + w - cw, y0, (if readWrapped.len <= lyReadRows: "all" else: $(100 * min(readTop + lyReadRows, readWrapped.len) div readWrapped.len) & "%"), cDim)
  let tx = x + cw
  var y = y0 + rh * 1.5
  for i in readTop ..< min(readWrapped.len, readTop + lyReadRows):
    let line = readWrapped[i]
    if line.key.len > 0:
      text(tx, y, line.key, cDimmer, true)
      text(tx + cw * KeyCols, y, line.text.fit(cols - KeyCols), line.color, line.bold)
    else: styledText(tx, y, line.text, line.color, line.bold)
    y += rh
  scrollbar(x + w, y0 + rh * 1.5, lyReadRows.float32 * rh, lyReadRows, readWrapped.len, readTop)

const HelpLines = [
  "NAVIGATION", "  j k / arrows     move          gg G / Home End   first / last",
  "  Ctrl-d Ctrl-u    half page     5j  12G           counted moves",
  "  h l / Tab        focus sources <-> stories <-> read",
  "  J K              next / previous source",
  "  n N              next / prev unread",
  "  in READ: j k line, Space / b page, gg G start / end",
  "", "ACTIONS",
  "  <N>o             open link [N] of the READ text",
  "  Enter / o        open in browser (marks read)",
  "  m / Space        toggle read   M  mark all in view read",
  "  r                mark the selected feed and all its headlines read",
  "  <N>r  :<N>r      mark everything older than N days read (selected feed, folder or ALL)",
  "  s                star          S  starred view",
  "  u                unread only   w  sort by time",
  "  e                hide / show empty feeds and folders",
  "  z  Z             close / open the folder (+ = closed)  /  all folders",
  "  a f t            sort by age / source / title (again = reverse)",
  "                   or click a column title",
  "  y                copy link     p  toggle the READ pane",
  "  R                refresh       + -  font size     ,  settings",
  "", "COMMAND LINE",
  "  /text            full-text search (Esc clears)",
  "  :add <url|website> [folder]   :del   :folder <name>   :import <file.opml>",
  "  :font [name] N   :fulltext on|off   :theme [name]   :read   :refresh   :settings   :q",
  "", "  Esc closes this help"]

proc drawHelp*(w, h: float32) =
  var cols = 0
  for line in HelpLines: cols = max(cols, line.runeLen)
  cols = min(cols + 3, max(20, int(w / cw)))
  let boxW = cw * float32(cols)
  let boxH = rh * float32(HelpLines.len + 2)
  let x = max(0'f32, (w - boxW) / 2)
  let y = max(0'f32, (h - boxH) / 2)
  fillRect(x - 2, y - 2, boxW + 4, boxH + 4, cAccent)
  fillRect(x, y, boxW, boxH, cBar)
  for i, line in HelpLines:
    let head = line.len > 0 and line[0] != ' '
    text(x + cw, y + rh * float32(i + 1), line, if head: cAccent else: cText, head)

proc drawPicker*(w, h: float32) =
  ## :add found several feeds: one line each (feed title, kind, address), the chosen one highlighted.
  let cols = clamp(int(w / cw) - 4, 20, 110)
  let rows = min(picker.len, max(1, int(h / rh) - 6))
  let top = clamp(pickerSel - rows div 2, 0, max(0, picker.len - rows))
  let boxW = cw * float32(cols)
  let boxH = rh * float32(rows + 4)
  let x = max(0'f32, (w - boxW) / 2)
  let y = max(0'f32, (h - boxH) / 2)
  fillRect(x - 2, y - 2, boxW + 4, boxH + 4, cAccent)
  fillRect(x, y, boxW, boxH, cBar)
  text(x + cw, y, ("FEEDS ON " & pickerSite).fit(cols - 2), cAccent, true)
  for r in 0 ..< rows:
    let p = top + r
    let feed = picker[p]
    let ry = y + rh * (float32(r) + 1.5)
    if p == pickerSel:
      fillRect(x, ry, boxW, rh, cSel)
      fillRect(x, ry, 3, rh, cAccent)
    let name = (if feed.title.len > 0: feed.title elif feed.linkTitle.len > 0: feed.linkTitle else: "(no title)")
    let nameCols = min(36, cols div 3)
    text(x + cw, ry, name.fit(nameCols), cBright, p == pickerSel)
    text(x + cw * float32(nameCols + 2), ry, feed.kind, cDim)
    text(x + cw * float32(nameCols + 7), ry, feed.url.fit(max(4, cols - nameCols - 8)), cText)
  text(x + cw, y + rh * (float32(rows) + 2.5), "j/k choose   Enter add   Esc cancel", cDim)

proc drawStatus*(y, w: float32) =
  fillRect(0, y, w, rh, cBar)
  hline(0, y, w, cLine)
  let (label, c) = case mode
    of mNormal: (" NORMAL ", cAccent)
    of mSearch: (" SEARCH ", cWarn)
    of mCmd: (" COMMAND ", cHot)
  fillRect(0, y + 1, cw * float32(label.len), rh - 1, c)
  text(0, y, label, cBg, true)
  let x = cw * float32(label.len + 1)
  case mode
  of mSearch:
    text(x, y, "/" & query, cBright)
    fillRect(x + cw * float32(query.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mCmd:
    text(x, y, ":" & cmdBuf, cBright)
    fillRect(x + cw * float32(cmdBuf.runeLen + 1), y + 3, cw * 0.6, rh - 6, cBright)
  of mNormal:
    if seekBusy():
      let (done, total) = seekProgress()
      let pct = min(99, done * 100 div max(1, total))   # 100 % only once the result is in
      let line = Spinner[int(epochTime() * 10) mod Spinner.len] & " looking for feeds on " & seekSite & "  " & $pct & " %"
      text(x, y, line.fit(max(10, int((w - x) / cw) - 8)), cWarn, true)
    elif msg.len > 0: text(x, y, msg.fit(max(10, int((w - x) / cw) - 8)), if deleting.kind != nkAll: cHot else: cText, deleting.kind != nkAll)
    else: text(x, y, "? help   j/k move   Enter open   / search   : command   R refresh   , settings", cDimmer)
    if pending.count > 0 or pending.g:
      textR(w - cw, y, (if pending.count > 0: $pending.count else: "") & (if pending.g: "g" else: ""), cWarn, true)

proc layoutPanes*(w: float32) =
  ## The widths of SOURCES, STORIES and READ for a window `w` wide (narrow windows drop SOURCES, then READ),
  ## kept in the ly* variables for the mouse.
  let cols = w / cw
  let navW = if cols >= 70: floor(cw * navCols.float32) else: 0'f32
  # at least 30 characters stay for the stories, however wide the other panes are set
  let readW = if showRead and cols >= 110: floor(min((w - navW) * readPct.float32 / 100, w - navW - cw * 30)) else: 0'f32
  lyW = w
  lyNavW = navW
  lyCenX = navW
  lyCenW = w - navW - readW
  lyReadX = w - readW
  lyY0 = rh

proc render*() =
  if not gfxHasTarget():
    if not gfxEnsureTarget(): return
  let (w, h) = clientSize()
  gfxBegin()
  clear(cBg)
  drawHeader(w)
  layoutPanes(w)
  let y0 = lyY0
  let y1 = h - rh
  let navW = lyNavW
  let readW = w - lyReadX
  if navW > 0:
    drawNav(0, y0, navW, y1 - y0)
    vline(navW - 1, y0, y1 - y0, cLine)
  else: lyNavRows = 0
  drawStories(navW, y0, lyCenW, y1 - y0)
  if readW > 0:
    vline(lyReadX, y0, y1 - y0, cLine)
    drawRead(lyReadX + 1, y0, readW - 1, y1 - y0)
  else:
    lyReadRows = 0
    if focus == pRead: focus = pStories
  drawStatus(y1, w)
  if showHelp: drawHelp(w, h)
  elif picker.len > 0: drawPicker(w, h)
  if not gfxEnd():
    gfxDropTarget()
    invalidate()
