## Keys and typed characters: normal mode (vim-like, with counts), search and command line.
from std/unicode import runeLen
from std/strutils import strip, split, rfind
import std/[sets, times]
import queries/queries
import win, cmdline
import state, model, readtext, fetching, commands, undo
from prefs import DefaultPt
from reader2/settings import Densities
import gettext_i18n

useDomain "feedmatrix"

proc readMax*(): int = max(0, readWrapped.len - layoutReadRows)

proc selectStory*(storyIndex: int, mouse = false) =
  ## Selecting another headline leaves the current one: that counts as read. A click on a headline is one use of its feed.
  let newIndex = clamp(storyIndex, 0, view.high)
  let marking = storyMarkId != 0   # `V`: moving marks a range, nothing counts as read
  jumps.note(shownSource)
  if newIndex != selectedStoryIndex and not marking:
    creditDwell()
    markRead(selectedStoryIndex, true)
  if mouse and markAboveRead: markReadAbove(newIndex)
  let again = mouse and selMouse and newIndex == selectedStoryIndex   # second click of a double click: counted already
  selectedStoryIndex = newIndex
  selSince = epochTime()
  selMouse = mouse
  if mouse and not again and selectedStoryIndex < view.len: database.bumpRank(view[selectedStoryIndex].feedId, nowUnix())
  picked = not marking
  ensureVisible()

proc stepFeed*(delta: int) =
  ## Another SOURCES row: its stories, from the top.
  let newIndex = clamp(selectedNavIndex + delta, 0, nav.high)
  if newIndex != selectedNavIndex:
    selectedNavIndex = newIndex
    ensureNavVisible()
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0

proc moveMarkCursor(row: int) =
  ## `V`: the marked lines end at `row`, which READ keeps in view.
  markCursor = clamp(row, 0, readWrapped.high)
  if markCursor < readFirstVisibleLine: readFirstVisibleLine = markCursor
  elif markCursor >= readFirstVisibleLine + layoutReadRows: readFirstVisibleLine = clamp(markCursor - layoutReadRows + 1, 0, readMax())
  setLineMark()

proc moveSel*(delta: int) =
  case focus
  of pSources: stepFeed(delta)
  of pStories:
    if view.len > 0: selectStory(selectedStoryIndex + delta)
  of pRead:
    if lineMark: moveMarkCursor(markCursor + delta)
    else: readFirstVisibleLine = clamp(readFirstVisibleLine + delta, 0, readMax())

proc gotoSel*(position: int) =
  case focus
  of pSources: moveSel(position - selectedNavIndex)
  of pStories:
    if view.len > 0: selectStory(position)
  of pRead:
    if lineMark: moveMarkCursor(position)
    else: readFirstVisibleLine = clamp(position, 0, readMax())

proc lastIndex*(): int =
  case focus
  of pSources: nav.high
  of pStories: view.high
  of pRead: (if lineMark: readWrapped.high else: readMax())

proc startLineMark*() =
  ## `V` in READ: the top line shown is marked; j/k, paging, gg/G move the mark's end, y / Ctrl-c copy, Esc ends.
  if focus != pRead or readWrapped.len == 0: return
  lineMark = true
  markAnchor = clamp(readFirstVisibleLine, 0, readWrapped.high)
  markCursor = markAnchor
  setLineMark()

proc copyMarked*(): bool =
  ## Copies the text marked in READ (mouse or `V`) and ends `V`; false when nothing is marked.
  let marked = markedText()
  if marked.len == 0: return false
  toClipboard(marked)
  statusMessage = tr("text copied")
  if lineMark:
    lineMark = false
    markTo = markFrom
  true

proc startStoryMark*() =
  ## `V` in STORIES: the moves extend the range from here, r / s / x act on it, `V` / Esc end it.
  if storyMarkId != 0: storyMarkId = 0
  elif selectedStoryIndex < view.len:
    storyMarkId = view[selectedStoryIndex].id
    picked = false

proc visibleStory(key: char, step: int): int =
  ## `H` / `M` / `L`: the top / middle / bottom headline shown, inside the scroll margin so that the list stays put.
  let first = firstVisibleStoryIndex
  var last = first
  var used = 0'f32
  for index in first .. view.high:
    used += storyH(index)
    if used > layoutListHeight: break
    last = index
  let margin = min(2, listRows() div 4)
  let top = if first > 0: min(last, first + margin) else: first
  let bottom = if last < view.high: max(top, last - margin) else: last
  case key
  of 'H': min(bottom, top + step - 1)
  of 'L': max(top, bottom - step + 1)
  else: (first + last) div 2

proc jumpSource*(dir: int) =
  ## Ctrl-o / Backspace, Ctrl-i: back / forth through the sources worked in; those not listed now are passed over.
  if dir < 0: jumps.note(shownSource)
  var at = jumps.at + dir
  while at >= 0 and at < jumps.list.len:
    let (kind, id) = parseSourceKey(jumps.list[at])
    for index, row in nav:
      if row.kind == kind and row.id == id:
        jumps.at = at
        stepFeed(index - selectedNavIndex)
        return
    at += dir
  statusMessage = if dir < 0: tr("no older source") else: tr("no newer source")

proc pageRows*(): int =
  case focus
  of pSources: max(1, layoutNavRows - 1)
  of pStories: max(1, listRows() - 1)
  of pRead: max(1, layoutReadRows - 2)

proc maxPane*(): Pane = (if showRead and layoutReadRows > 0: pRead else: pStories)

proc nextUnread*(dir: int) =
  var index = selectedStoryIndex + dir
  while index >= 0 and index < view.len:
    if not view[index].read:
      selectStory(index)
      return
    index += dir
  statusMessage = tr("no more unread")

proc openSel*() =
  storyMarkId = 0
  if selectedStoryIndex < view.len:
    jumps.note(shownSource)
    openUrl(database.storyBody(view[selectedStoryIndex].id).url)
    doneLater(selectedStoryIndex)   # opened in the browser = read, in any view
    markRead(selectedStoryIndex, true)

proc focusStep*(delta: int) = setFocus(Pane(clamp(ord(focus) + delta, 0, ord(maxPane()))))

proc foldIdOf(row: NavRow): int64 =
  ## The `collapsed` entry of the group the row heads or is listed in, 0 = none.
  if row.kind == nkErrors or row.inErrors: ErrorsFoldId
  elif row.kind == nkFeatured or row.inFeatured: FeaturedFoldId
  elif row.kind == nkFolder: row.id
  elif row.kind == nkFeed: row.folderId
  else: 0

proc toggleAllFolds() =
  if collapsed.len > 0: collapsed.clear()
  else:
    for folder in folderList: collapsed.incl folder.id
    collapsed.incl ErrorsFoldId
    collapsed.incl FeaturedFoldId

proc toggleFold*(all = false) =
  ## `z`: close / open the folder of the selected SOURCES row (a feed selects its folder first, so the selection stays
  ## visible); `Z`: close every folder, or open all when some are closed.
  if all: toggleAllFolds()
  else:
    let id = foldIdOf(nav[selectedNavIndex])
    if id == 0: return
    if id in collapsed: collapsed.excl id else: collapsed.incl id
    for rowIndex, navRow in nav:
      if navRow.kind in {nkFolder, nkErrors, nkFeatured} and foldIdOf(navRow) == id: selectedNavIndex = rowIndex
  reloadCounts()
  ensureNavVisible()
  rebuildView(0)
  firstVisibleStoryIndex = 0
  savePrefs()

proc fontStep*(delta: int) =
  fontPt = clamp(fontPt + delta, 8, 40)
  applyFont()
  savePrefs()

proc actionRange(count: int): Slice[int] =
  ## What r / s / x act on: the `V` range, else `count` headlines from the selected one; empty: the selected one alone.
  if storyMarkId != 0:
    result = markedStories()
    storyMarkId = 0
  elif count > 1 and selectedStoryIndex < view.len:
    result = selectedStoryIndex .. min(view.high, selectedStoryIndex + count - 1)
  else: result = 1 .. 0

proc toggleRead*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleReadRange(range)
  elif selectedStoryIndex < view.len:
    let story = view[selectedStoryIndex]
    markRead(selectedStoryIndex, not story.read)
    pushUndo(UndoEntry(kind: ukRead, ids: @[story.id], flag: story.read, label: (if story.read: tr("marked unread: $1", [story.title]) else: tr("marked read: $1", [story.title]))))

proc toggleStar*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleStarRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    pushUndo(UndoEntry(kind: ukStar, id: view[selectedStoryIndex].id, label: (if view[selectedStoryIndex].starred: tr("unstarred: $1", [title]) else: tr("starred: $1", [title]))))
    database.toggleStar(view[selectedStoryIndex].id)
    view[selectedStoryIndex].starred = not view[selectedStoryIndex].starred
    reloadCounts()

proc toggleLater*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleLaterRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    if view[selectedStoryIndex].later > 0: setLater(selectedStoryIndex, 0, tr("off later: $1", [title]))
    else: setLater(selectedStoryIndex, nowUnix(), tr("read later: $1", [title]))

proc toggleMarkedView(kind: NavKind) =
  ## S / X: to the STARRED / READ LATER row, again: back to ALL.
  selectedNavIndex = (if nav[selectedNavIndex].kind == kind: 0 else: 1 + ord(kind) - ord(nkStar))
  ensureNavVisible()
  query = ""
  rebuildView(0)

proc toggleStarredView*() = toggleMarkedView(nkStar)
proc toggleLaterView*() = toggleMarkedView(nkLater)

proc sortByTime*() =
  sortCol = scNone
  sortRev = false
  rebuildView()
  savePrefs()
  statusMessage = tr("sort: $1", [sortName(scNone)])

proc cycleSort*() =
  ## `t`: the next order, time -> age -> source -> headline -> time.
  if sortCol == SortCol.high: sortByTime()
  else: sortBy(succ(sortCol))

proc copyLink*() =
  if selectedStoryIndex < view.len:
    toClipboard(database.storyBody(view[selectedStoryIndex].id).url)
    statusMessage = tr("link copied")

proc moveChar*(key: char, count: int): bool =
  ## The moves of normal mode (`count` = typed count, 0 = none); false: not a move.
  let step = max(1, count)
  case key
  of 'j': moveSel(step)
  of 'k': moveSel(-step)
  of 'g': gotoSel(step - 1)
  of 'G': gotoSel(if count > 0: count - 1 else: lastIndex())
  of 'h': focusStep(-1)
  of 'l': focusStep(1)
  of 'J': stepFeed(step)
  of 'K': stepFeed(-step)
  of 'n': nextUnread(1)
  of 'N': nextUnread(-1)
  of 'H', 'M', 'L':
    if focus == pStories and view.len > 0: selectStory(visibleStory(key, step))
  else: return false
  true

proc storyChar(key: char, count: int): bool =
  ## The keys that act on headlines or on the text read; false: another key.
  case key
  of 'o':
    if count > 0: openLink(count) else: openSel()
  of 'r': toggleRead(count)
  of 'R': markFeedRead(count)
  of 's': toggleStar(count)
  of 'x': toggleLater(count)
  of 'y':
    if not (lineMark and copyMarked()): copyLink()
  of 'V':
    if focus == pStories: startStoryMark()
    else: startLineMark()
  else: return false
  true

proc listingChar(key: char): bool =
  ## The keys that change what the panes list and show; false: another key.
  case key
  of 'u':
    unreadOnly = not unreadOnly
    rebuildView()
  of 'i': togglePictures()
  of 'v': cycleView()
  of 'e':
    hideEmpty = not hideEmpty
    reloadCounts()
    rebuildView()
  of 'S': toggleStarredView()
  of 'X': toggleLaterView()
  of 'z': toggleFold()
  of 'Z': toggleFold(all = true)
  of 'p':
    showRead = not showRead
    if not showRead and focus == pRead: focus = pStories
  of 't': cycleSort()
  of 'T':
    if sortCol == scNone: statusMessage = tr("sort: time cannot be reversed (t picks another order)")
    else: sortBy(sortCol)   # the same column again reverses
  else: return false
  true

proc actionChar*(key: char, count = 0) =
  ## Everything of normal mode that is not a move (`count` = typed count, 0 = none).
  if key notin {'V', 'r', 's', 'x'}: storyMarkId = 0
  if storyChar(key, count) or listingChar(key): return
  case key
  of '/': mode = mSearch
  of ':':
    mode = mCmd
    commandText = ""
  of '?': (helpAbout = false; showHelp = true)
  of ',': openSettings()
  of '+', '=': fontStep(1)
  of '-': fontStep(-1)
  else: discard

proc pressButton*(key: char) =
  ## A click on a button of mouse mode: what its key does in normal mode, or :add, :del, undo, the mode switch.
  statusMessage = ""
  pending = Pending()
  case key
  of RefreshKey: refreshNow()
  of AddKey:
    mode = mCmd
    commandText = "add "
  of DelKey:
    deleteCmd()
    if deleting.kind != nkAll: confirmDelete(askYesNo(statusMessage.split("?")[0] & "?"))
  of UndoKey: openUndo()
  of ModeKey: setMouseMode(not mouseMode)
  of 'j', 'k':   # previous / next headline, whatever pane has the focus
    setFocus(pStories)
    discard moveChar(key, 0)
  else:
    if not moveChar(key, 0): actionChar(key)
  invalidate()

proc normalChar*(typedChar: int) =
  if typedChar >= 128: return
  let pressed = pending.press(chr(typedChar))
  if pressed.key == '\0':
    invalidate()                       # shows the count
    return
  statusMessage = ""
  if not moveChar(pressed.key, pressed.count): actionChar(pressed.key, pressed.count)
  invalidate()

proc pushUtf8*(text: var string, typedChar: int) =
  if typedChar < 0x80: text.add char(typedChar)
  elif typedChar < 0x800:
    text.add char(0xC0 or (typedChar shr 6)); text.add char(0x80 or (typedChar and 0x3F))
  else:
    text.add char(0xE0 or (typedChar shr 12)); text.add char(0x80 or ((typedChar shr 6) and 0x3F)); text.add char(0x80 or (typedChar and 0x3F))

proc popUtf8*(text: var string) =
  while text.len > 0:
    let last = text[^1].ord
    text.setLen(text.len - 1)
    if (last and 0xC0) != 0x80: break

proc searchTyped*() =
  ## Live search; 1-2 letters match too much of the index (60-200 ms), so they wait for the third (or Enter).
  ## From the third letter on the search waits for a pause in typing (SearchDelayMs; FTS over 100 000 stories takes 25-45 ms).
  if query.runeLen == 0:
    killTimer(SearchTimer)
    rebuildView(0)
  elif query.runeLen >= 3: setTimer(SearchTimer, SearchDelayMs)   # a running timer restarts
  else: killTimer(SearchTimer)

proc historyKey(dir: int) =
  ## Up / Down in the `:` or `/` line: older / newer entries starting with what was typed.
  let target = if mode == mSearch: addr query else: addr commandText
  let history = if mode == mSearch: addr searchHistory else: addr cmdHistory
  if historyAt < 0:
    historyAt = history[].len
    historyDraft = target[]
  historyAt = historyStep(history[], historyDraft, historyAt, dir)
  target[] = if historyAt < history[].len: history[][historyAt] else: historyDraft
  if mode == mSearch: searchTyped()

proc textChanged() =
  if mode == mSearch: searchTyped()

proc enterLine() =
  ## Enter in the `:` or `/` line.
  let was = mode
  mode = mNormal
  if was == mCmd:
    let line = commandText
    commandText = ""
    historyAdd(cmdHistory, line)
    runCmd(line)
  else:
    killTimer(SearchTimer)
    historyAdd(searchHistory, query)
    if query.runeLen > 0: rebuildView(0)
    focus = pStories

proc clipboardLine(): string =
  ## The clipboard on one line.
  for character in fromClipboard():
    if character in {'\r', '\n', '\t'}: result.add ' '
    elif character >= ' ': result.add character
  result = result.strip()

proc eraseChar(target: var string) =
  ## Backspace; on an empty line it leaves the input.
  if target.len == 0:
    mode = mNormal
    return
  popUtf8(target)
  textChanged()

proc inputChar*(typedChar: int) =
  let target = if mode == mSearch: addr query else: addr commandText
  historyAt = -1
  case typedChar
  of 27:
    killTimer(SearchTimer)
    if mode == mSearch:
      query = ""
      rebuildView()
    mode = mNormal
  of 13: enterLine()
  of 9:   # Tab: a feed or folder name fitting several opens the picker to choose; else completes as far as they agree
    if mode == mCmd and not openNamePicker(commandText): commandText = complete(commandText, feedTitles, folderNames)
  of 8: eraseChar(target[])
  of 21, 23:   # Ctrl-U: the line, Ctrl-W: the last word
    let kept = target[].strip(leading = false)
    target[].setLen(if typedChar == 21: 0 else: kept.rfind(' ') + 1)
    textChanged()
  of 22:   # Ctrl-V (Shift-Insert comes here too): the clipboard on one line
    target[].add clipboardLine()
    textChanged()
  else:
    if typedChar >= 32:
      pushUtf8(target[], typedChar)
      textChanged()
  invalidate()

proc escKey*() =
  ## Esc steps back: `V` marking first, then the search, then to STORIES.
  if storyMarkId != 0: storyMarkId = 0
  elif lineMark:
    lineMark = false
    markTo = markFrom
  elif query.len > 0:
    query = ""
    rebuildView()
  else: focus = pStories

proc moveKey(key: Key, repeatCount: int): bool =
  ## Arrows up / down, paging, Home / End, Space / Shift-Space; false: another key.
  case key
  of kDown: moveSel(repeatCount)
  of kUp: moveSel(-repeatCount)
  of kPageDown: moveSel(pageRows())
  of kPageUp: moveSel(-pageRows())
  of kHome: gotoSel(0)
  of kEnd: gotoSel(lastIndex())
  of kSpace:
    if focus == pRead and readFirstVisibleLine >= readMax() and not lineMark: nextUnread(1)   # end of the text: on to the next unread story
    else: moveSel(pageRows())
  of kShiftSpace: moveSel(-pageRows())
  else: return false
  true

proc paneKey(key: Key): bool =
  ## The keys that move the focus to another pane; false: another key.
  case key
  of kTab: setFocus(if focus >= maxPane(): pSources else: succ(focus))
  of kBackTab: setFocus(if focus == pSources: maxPane() else: pred(focus))
  of kLeft: focusStep(-1)
  of kRight: focusStep(1)
  else: return false
  true

proc specialKey*(key: Key, repeatCount: int): bool =
  ## Arrows, paging, Enter, Esc, Tab, F keys, Space / Shift-Space (`repeatCount`: the typed count, at least 1); false: not handled.
  if moveKey(key, repeatCount) or paneKey(key): return true
  case key
  of kEnter:
    if focus == pSources: focus = pStories else: openSel()
  of kEsc: escKey()
  of kF1: (helpAbout = false; showHelp = true)
  of kF11: setMouseMode(not mouseMode)
  of kF9: setLayout((density + 1) mod Densities.len)
  of kF2:   # rename, as in Explorer; the old name is not filled in (renCmd would read "old new")
    mode = mCmd
    commandText = "ren "
  of kF5: refreshNow()
  of kDelete:
    if focus == pSources: deleteCmd()
  else: return false
  true

proc ctrlLetter*(letter: char, count = 1): bool =
  ## Ctrl-d / Ctrl-u half pages, Ctrl-f search, Ctrl-r refresh, Ctrl-z undo list, Ctrl-c copy link, Ctrl-0 font size
  ## back to the default, Ctrl-e / Ctrl-y scroll READ, Ctrl-o / Ctrl-i source back / forth; false: not handled.
  case letter
  of 'C':   # the text marked in READ, else the link
    if not (focus == pRead and copyMarked()): copyLink()
  of '0':
    fontPt = DefaultPt
    applyFont()
    savePrefs()
  of 'E': readFirstVisibleLine = clamp(readFirstVisibleLine + count, 0, readMax())
  of 'Y': readFirstVisibleLine = clamp(readFirstVisibleLine - count, 0, readMax())
  of 'O': jumpSource(-1)
  of 'I': jumpSource(1)
  of 'D': moveSel(max(1, pageRows() div 2))
  of 'U': moveSel(-max(1, pageRows() div 2))
  of 'F': mode = mSearch
  of 'R': refreshNow()
  of 'Z': openUndo()
  else: return false
  true

proc keyInPicker(key: Key): bool =
  case key
  of kLetter: return false   # j / k / q come as characters
  of kEnter, kEsc:
    if pickerFill.len > 0: return false   # as characters: else the Enter's character would run the filled-in command at once
    if key == kEnter: pickerChoose() else: pickerClose()
  of kDown: pickerMove(1)
  of kUp: pickerMove(-1)
  else: discard
  invalidate()
  true

proc keyInUndoWindow(key: Key): bool =
  case key
  of kLetter: return false   # j / k / q come as characters
  of kDown: undoMove(1)
  of kUp: undoMove(-1)
  of kEnter: undoChoose()
  of kEsc: undoClose()
  else: discard
  invalidate()
  true

proc onKeyDown*(key: Key, letter: char): bool =
  ## Returns true when handled.
  if showHelp:
    showHelp = false
    invalidate()
    return true
  if picker.len > 0: return keyInPicker(key)
  if undoOpen: return keyInUndoWindow(key)
  if mode != mNormal:
    if key notin {kUp, kDown}: return false
    historyKey(if key == kUp: -1 else: 1)
    invalidate()
    return true
  if key == kLetter and not ctrlDown(): return false   # plain letters come as characters (counts stay pending)
  if deleting.kind != nkAll:                           # :del asked: Esc, Enter, arrows ... keep the feed
    confirmDelete(false)
    invalidate()
    return true
  let repeatCount = max(1, pending.count)
  pending = Pending()
  result = (if key == kLetter: ctrlLetter(letter, repeatCount) else: specialKey(key, repeatCount))
  if result: invalidate()
