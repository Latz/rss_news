## FeedMatrix's main window: SignalGrid's dense terminal look and keys (Direct2D, j/k with counts, gg/G, `:` commands,
## mode chip, `?` help) on the FeedMatrix store (folders, OPML, FTS5 search) with reader2's full text in the READ pane.
## SOURCES | STORIES | READ, a top strip and a status line. State is module-level, like SignalGrid's app.nim.
## This module holds the entry points for the window procedure; the parts, in dependency order:
##   state (shared state, helpers) -> model (lists, selection) -> readtext (READ content) -> fetching (fetcher, daemon,
##   settings) -> commands (`:` line) -> input (keys) -> draw (one frame) -> app
import std/[math, times, tables]
import feedlink
from feedseeker import FoundFeed
import store/store, queries/queries
from std/os import `/`, fileExists
from std/strutils import strip
from std/unicode import runeLen
import reader2/settings
from reader2/askdlg import ask
import gfx
import win
import state, model, pictures, readtext, fetching, commands, input, draw, feedmenu, undo
from theme import AutoTheme
import gettext_i18n

useDomain "feedmatrix"

# ---------------------------------------------------------------- entry points for the window procedure
proc appFilesChanged*() =
  ## One of the watched files changed (WM_FILECHANGED); an editor writes in several steps, so wait a moment.
  setTimer(FileTimer, FileSettleMs)

proc appInit*(openedDatabase: PDb, dir, feedState: string) =
  database = openedDatabase
  workDir = dir
  stateFile = feedState
  prefsPath = dir / "settings.json"
  feedsPath = dir / "feeds.json"
  setPictureCache(dir / "images")
  loadPrefs()
  if fileExists(feedsPath): reloadFeedsFile(startup = true)
  else: writeFeedsFile()
  reloadCounts()
  recomputeHeat()
  rebuildView(0)
  focus = pSources   # the arrows move the restored feed at once; j/k still go to the headlines

proc appFont*(dpi: float32): (string, float32) =
  dpiScale = dpi
  (fontName, float32(fontPt) * dpiScale)

proc appSetDpi*(scale: float32) =
  dpiScale = scale
  applyFont()

proc appShown*() =
  ## The window is visible: clock timer and the feed link. Its first event starts the own fetching when no daemon runs.
  setTimer(ClockTimer, 30_000)
  watchFiles(workDir, @["settings.json", "feeds.json"])
  startLink(linkConfig())
  daemonWatch()

proc collectEvents() =
  ## What the background threads delivered since the last frame: daemon events, fetch progress, full texts.
  collectLink()
  if refreshing: collectRefresh()
  elif linkBuiltinActive() and epochTime() - lastRefresh > AutoRefreshSec: startRefreshNow(manual = false)
  collectTexts()
  collectPictures()
  collectSeek()
  syncRead()

proc appRender*() =
  collectEvents()
  render()

proc appKey*(key: Key, letter: char): bool = onKeyDown(key, letter)

proc pickerChar(typedChar: int) =
  ## The arrows come through onKeyDown, Enter and Esc too except for a name choice (pickerFill).
  case chr(typedChar)
  of '\r': (if pickerFill.len > 0: pickerChoose())
  of '\e': (if pickerFill.len > 0: pickerClose())
  of 'j': pickerMove(1)
  of 'k': pickerMove(-1)
  of 'q': pickerClose()
  else: discard
  invalidate()

proc undoChar(typedChar: int) =
  ## Enter, Esc and the arrows come through onKeyDown.
  case chr(typedChar)
  of 'j': undoMove(1)
  of 'k': undoMove(-1)
  of 'q': undoClose()
  else: discard
  invalidate()

proc appChar*(typedChar: int) =
  ## A typed character (Esc = 27, Enter = 13, Backspace = 8 included).
  if showHelp:
    if typedChar in [27, ord('q'), ord('?')]:
      showHelp = false
      invalidate()
    return
  if picker.len > 0:
    pickerChar(typedChar)
    return
  if undoOpen:
    undoChar(typedChar)
    return
  if mode != mNormal: inputChar(typedChar)
  elif deleting.kind != nkAll:
    if typedChar >= 32:
      confirmDelete(typedChar in [ord('y'), ord('Y')])
      invalidate()
  elif typedChar == 8:
    jumpSource(-1)   # Backspace: back, as in a browser (Ctrl-o)
    invalidate()
  elif typedChar > 32 and not ctrlDown(): normalChar(typedChar)   # Space comes as kSpace

proc appFocusPane*(pane: int) =
  ## Alt+1/2/3: SOURCES, STORIES, READ (READ only while it is shown).
  if showHelp or picker.len > 0 or undoOpen or mode != mNormal: return
  setFocus(Pane(clamp(pane - 1, 0, ord(maxPane()))))
  invalidate()

proc appTimer*(timerId: int) =
  if timerId == IconTimer:
    if refreshing or epochTime() < iconTurnUntil: nextIconFrame()
    else:
      killTimer(IconTimer)
      resetIcon()
    return                       # the window itself needs no repaint
  if timerId == FileTimer:
    killTimer(FileTimer)
    reloadPrefsFile()
    reloadFeedsFile()
  if timerId == DaemonTimer: daemonTick()
  if timerId == MessageTimer: killTimer(MessageTimer)   # the repaint below lets the message go
  if timerId == SearchTimer:
    killTimer(SearchTimer)
    if mode == mSearch: rebuildView(0)
  if timerId == ClockTimer:
    let minute = nowUnix() div 60
    if minute != lastMinute:
      lastMinute = minute
      recomputeHeat()
  invalidate()


proc scrollList(newTop: int) =
  ## The list moves, the selection stays; headlines leaving over the top edge count as read.
  let old = firstVisibleStoryIndex
  firstVisibleStoryIndex = clamp(newTop, 0, view.len)   # view.len: the last headline has left over the top edge too
  for storyIndex in old ..< firstVisibleStoryIndex: markRead(storyIndex, true, reading = false)
  listFree = true

proc onListBar(mouseX, mouseY: float32): bool =
  ## The right 10 px of STORIES (mirrors draw.scrollbar, which is always shown there).
  view.len > 0 and mouseY >= layoutListY and mouseX < layoutStoriesX + layoutStoriesWidth and mouseX >= layoutStoriesX + layoutStoriesWidth - 10

proc dragListBar(mouseY: float32) =
  ## The thumb's centre follows the mouse (inverse of draw.scrollbar, total = view.len + rows).
  let thumb = max(8'f32, layoutListHeight * layoutListRows.float32 / float32(view.len + layoutListRows))
  let thumbFraction = clamp((mouseY - layoutListY - thumb / 2) / max(1'f32, layoutListHeight - thumb), 0, 1)
  scrollList(int(round(thumbFraction * float32(view.len))))

proc onNavBar(mouseX, mouseY: float32): bool =
  ## The right 10 px of SOURCES (mirrors the bar drawNav draws).
  nav.len > layoutNavRows and layoutNavRows > 0 and mouseY >= layoutTopY + rh and mouseX < layoutNavWidth and mouseX >= layoutNavWidth - 10

proc dragNavBar(mouseY: float32) =
  let trackHeight = layoutNavRows.float32 * rh
  let thumb = max(8'f32, trackHeight * layoutNavRows.float32 / float32(nav.len))
  let thumbFraction = clamp((mouseY - layoutTopY - rh - thumb / 2) / max(1'f32, trackHeight - thumb), 0, 1)
  firstVisibleNavIndex = int(round(thumbFraction * float32(nav.len - layoutNavRows)))
  navFree = true

proc onReadBar(mouseX, mouseY: float32): bool =
  ## The right 10 px of READ, only while the text is longer than the pane (mirrors draw.drawRead).
  layoutReadRows > 0 and readWrapped.len > layoutReadRows and mouseY >= layoutTopY + rh * 1.5 and mouseX >= layoutWidth - 10

proc dragReadBar(mouseY: float32) =
  let trackHeight = layoutReadRows.float32 * rh
  let thumb = max(8'f32, trackHeight * layoutReadRows.float32 / float32(readWrapped.len))
  let thumbFraction = clamp((mouseY - layoutTopY - rh * 1.5 - thumb / 2) / max(1'f32, trackHeight - thumb), 0, 1)
  readFirstVisibleLine = clamp(int(round(thumbFraction * float32(readWrapped.len - layoutReadRows))), 0, readMax())

proc appWheel*(wheelSteps: int, ctrlHeld: bool, mouseX: float32) =
  if ctrlHeld: fontStep(if wheelSteps > 0: 1 else: -1)
  elif layoutReadRows > 0 and mouseX >= layoutReadX:
    readFirstVisibleLine = clamp(readFirstVisibleLine - wheelSteps * 3, 0, readMax())
  elif mouseX < layoutNavWidth:   # the list moves, the selection stays
    firstVisibleNavIndex = clamp(firstVisibleNavIndex - wheelSteps * 3, 0, max(0, nav.len - max(1, layoutNavRows)))
    navFree = true
  else: scrollList(firstVisibleStoryIndex - wheelSteps * 3)
  invalidate()

proc borderAt(mouseX: float32): int =
  ## 1: the border between the feed list and the stories, 2: between the stories and READ (4 px either side), else 0.
  if layoutNavWidth > 0 and abs(mouseX - layoutNavWidth) <= 4: 1
  elif layoutReadRows > 0 and abs(mouseX - layoutReadX) <= 4: 2
  else: 0

proc readGap(mouseX, mouseY: float32): tuple[row, col: int] =
  ## The gap between two READ cells nearest the mouse (mirrors draw.drawRead: first line at layoutTopY + rh * 1.5, text
  ## at layoutReadX + 1 + cw); a mark runs from gap to gap.
  let row = readFirstVisibleLine + int(floor((mouseY - layoutTopY - rh * 1.5) / rh))
  (clamp(row, 0, max(0, readWrapped.high)), max(0, int(round((mouseX - layoutReadX - 1 - readMargin()) / cw))))

proc appOverBorder*(mouseX: float32): bool = dragging in 1 .. 2 or (dragging == 0 and borderAt(mouseX) != 0)

proc overTitle(mouseX, mouseY: float32): bool =
  ## The mouse is on the text of a READ title line (mirrors draw.drawRead: text at layoutReadX + 1 + cw).
  if layoutReadRows == 0 or mouseX < layoutReadX or mouseY < layoutTopY + rh * 1.5: return false
  let row = readFirstVisibleLine + int((mouseY - layoutTopY - rh * 1.5) / rh)
  row in 0 ..< readWrapped.len and readWrapped[row].isTitle and
    mouseX >= layoutReadX + 1 + readMargin() and mouseX < layoutReadX + 1 + readMargin() + cw * float32(readWrapped[row].text.runeLen)

proc linkUnder(mouseX, mouseY: float32): int =
  ## The link number under the mouse, 0 = none; clickRead opens it.
  if layoutReadRows > 0 and mouseX >= layoutReadX + 1 + readMargin() and mouseY >= layoutTopY + rh * 1.5:
    result = linkAt(readFirstVisibleLine + int((mouseY - layoutTopY - rh * 1.5) / rh), int((mouseX - layoutReadX - 1 - readMargin()) / cw))

proc appOverTitle*(mouseX, mouseY: float32): bool = dragging == 0 and (buttonAt(mouseX, mouseY) >= 0 or overTitle(mouseX, mouseY) or linkUnder(mouseX, mouseY) > 0)

proc keyName(key: char): string =
  case key
  of AddKey: ":add"
  of DelKey: tr("Del")   # translators: the key on the keyboard
  of UndoKey: tr("Ctrl-z")
  of ModeKey: "F11"
  of RefreshKey: "F5"
  else: $key

proc pictureUnder(mouseX, mouseY: float32): string =
  ## The address of the READ picture under the mouse (mirrors draw.drawRead), "" = none.
  if layoutReadRows == 0 or mouseX < layoutReadX: return ""
  let firstY = layoutTopY + rh * 1.5
  let textX = layoutReadX + 1 + readMargin()
  if mouseY < firstY or mouseX < textX: return ""
  for lineIndex in max(0, readFirstVisibleLine - layoutReadRows) ..< min(readWrapped.len, readFirstVisibleLine + layoutReadRows):
    let line = readWrapped[lineIndex]
    let top = firstY + rh * float32(lineIndex - readFirstVisibleLine)
    if line.picture.len > 0 and mouseX < textX + line.pictureW and mouseY >= top and mouseY < top + line.pictureH: return line.picture

proc feedHover(navIndex: int): string =
  ## Address and error of the feed in this row of SOURCES, "" for any other row.
  if navIndex notin 0 ..< nav.len or nav[navIndex].kind != nkFeed: return
  result = nav[navIndex].url
  for feed in feedList:
    if feed.id == nav[navIndex].id and feed.error.len > 0: result.add "   ⚠ " & feed.error

proc storyHover(story: StoryRow): string =
  ## A headline cut short in STORIES: all of it, source, author, time.
  if story.title.runeLen <= layoutTitleChars * (if wrapHeadlines: 2 else: 1): return   # shortcut: wrapped lines counted as full, a title just over the edge may stay unshown
  story.title & "   · " & story.feedTitle & (if story.author.len > 0: " · " & story.author else: "") & " · " &
    story.published.fromUnix.local.format("yyyy-MM-dd HH:mm")

proc hoverInfo(mouseX, mouseY: float32, storyRow: int): string =
  ## The status line text for what is under the mouse: a button (with its key), a feed in SOURCES (address, error),
  ## a headline cut short in STORIES (all of it, source, author, time), a picture in READ (its address).
  let button = buttonAt(mouseX, mouseY)
  if button >= 0: return tr("$1   key $2", [buttons[button].label, keyName(buttons[button].key)])
  if mouseX < layoutNavWidth and mouseY >= layoutTopY + rh and (layoutBottomY == 0 or mouseY < layoutBottomY):
    return feedHover(firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh))
  if storyRow >= 0: return storyHover(view[firstVisibleStoryIndex + storyRow])
  pictureUnder(mouseX, mouseY)

proc appMouseUp*() =
  if dragging != 0:
    if dragging < 3: savePrefs()
    dragging = 0

proc pickerRowAt(mouseX, mouseY: float32): int =
  ## The shown picker row under the mouse, -1 = beside the rows.
  let row = int(floor((mouseY - pickerY) / rh))
  if mouseX >= pickerX and mouseX < pickerX + pickerWidth and row in 0 ..< pickerRows: row else: -1

proc dragTo(mouseX, mouseY: float32) =
  ## The mouse is at this point with the button held: moves what `dragging` names.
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

proc storyRowAt(mouseX, mouseY: float32): int =
  ## The shown row of STORIES with a headline under the mouse, -1 = none.
  result = -1
  if mouseX >= layoutStoriesX and mouseX < layoutStoriesX + layoutStoriesWidth and mouseY >= layoutListY:
    let row = rowAt(mouseY - layoutListY)
    if firstVisibleStoryIndex + row < view.len: result = row

proc appMouseMove*(mouseX, mouseY: float32) =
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

proc appMouseLeave*() =
  if hoverRow != -1 or hoverButton != -1 or hoverLink != 0 or hoverText.len > 0:
    hoverRow = -1
    hoverButton = -1
    hoverLink = 0
    hoverText = ""
    invalidate()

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

proc startBarDrag(mouseX, mouseY: float32): bool =
  ## A press on a scrollbar jumps there and starts dragging it; false: there is none.
  if onReadBar(mouseX, mouseY): dragging = 5
  elif onNavBar(mouseX, mouseY): dragging = 4
  elif mouseX >= layoutNavWidth and onListBar(mouseX, mouseY): dragging = 3
  else: return false
  dragTo(mouseX, mouseY)
  true

proc clickSources(mouseX, mouseY: float32, double: bool) =
  setFocus(pSources)
  let navIndex = firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh)
  if navIndex notin 0 ..< nav.len: return
  if navIndex != selectedNavIndex:
    selectedNavIndex = navIndex
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
  if navIndex == selectedNavIndex and navIndex < nav.len and nav[navIndex].kind in {nkFolder, nkErrors, nkFeatured}:   # double click, or a click on its "+" / "-": fold / unfold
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

proc appMenuPoint*(): tuple[x, y: float32, ok: bool] =
  ## The menu key / Shift-F10: a point on the selected SOURCES row (window coordinates) when it is a feed in view.
  let visibleRow = selectedNavIndex - firstVisibleNavIndex
  if focus == pSources and layoutNavWidth > 0 and selectedNavIndex in 0 ..< nav.len and nav[selectedNavIndex].kind == nkFeed and
     visibleRow in 0 ..< layoutNavRows:
    result = (cw * 3, layoutTopY + rh * (float32(visibleRow) + 1.5), true)

proc appRightClick*(mouseX, mouseY: float32) =
  ## A feed name in SOURCES: select it and open its menu beside the mouse.
  if showHelp or picker.len > 0 or undoOpen: return
  if mouseX >= layoutNavWidth: return
  let navIndex = firstVisibleNavIndex + int((mouseY - layoutTopY - rh) / rh)
  if mouseY < layoutTopY + rh or navIndex < 0 or navIndex >= nav.len or nav[navIndex].kind != nkFeed: return
  if navIndex != selectedNavIndex:
    selectedNavIndex = navIndex
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
    invalidate()
  let (feedId, title) = (nav[navIndex].id, nav[navIndex].label)
  let pictures = feedPictures(feedId)   # its own setting, also while :images all is on
  picker = @[FoundFeed(title: tr("Rename feed")), FoundFeed(title: tr("Details")),
             FoundFeed(title: if pictures: tr("Pictures: on") else: tr("Pictures: off"))]
  pickerMenu = @[
    proc () = ask(hwnd, tr("Rename feed"), tr("New name of \"$1\"", [title]), "", proc (value: string): string =
      renameFeed(feedId, value.strip())
      ""),
    proc () = showStats(hwnd, title, database.feedStats(feedId, epochTime().int64), @(heatMap.counts.getOrDefault(feedId))),
    proc () = setPictures(feedId, not pictures)]
  pickerSel = 0
  pickerSite = title
  (pickerMenuX, pickerMenuY) = (mouseX, mouseY)
  invalidate()

proc appSystemThemeChanged*() =
  ## The desktop switched light / dark or its accent colour: theme "auto" follows.
  if themeName == AutoTheme: setTheme(AutoTheme)

proc appImport*(path: string) =
  ## `--import-opml <file>` handed over by a second start (Linux: the running instance does the import).
  importCmd(@[path])
  invalidate()

proc appShutdown*() =
  killTimer(ClockTimer)
  creditDwell()
  if selectedNavIndex < nav.len:
    lastSource = sourceKey(nav[selectedNavIndex])
    savePrefs()
  stopLink()   # the thread only; the daemon keeps running for the other programs
