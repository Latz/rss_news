## Keys and typed characters: normal mode (vim-like, with counts), search and command line.
from std/unicode import runeLen
from std/strutils import strip
import std/[sets, times]
import queries
import win, cmdline
import state, model, readtext, fetching, commands

proc readMax*(): int = max(0, readWrapped.len - lyReadRows)

proc selectStory*(p: int, mouse = false) =
  ## Selecting another headline leaves the current one: that counts as read. A click on a headline is one use of its feed.
  let n = clamp(p, 0, view.high)
  if n != selPos:
    creditDwell()
    markRead(selPos, true)
  let again = mouse and selMouse and n == selPos   # second click of a double click: counted already
  selPos = n
  selSince = epochTime()
  selMouse = mouse
  if mouse and not again and selPos < view.len: db.bumpRank(view[selPos].feedId, nowUnix())
  picked = true
  ensureVisible()

proc stepFeed*(delta: int) =
  ## Another SOURCES row: its stories, from the top.
  let n = clamp(navSel + delta, 0, nav.high)
  if n != navSel:
    navSel = n
    ensureNavVisible()
    query = ""
    rebuildView(0)
    topPos = 0

proc moveSel*(delta: int) =
  case focus
  of pSources: stepFeed(delta)
  of pStories:
    if view.len > 0: selectStory(selPos + delta)
  of pRead: readTop = clamp(readTop + delta, 0, readMax())

proc gotoSel*(p: int) =
  case focus
  of pSources: moveSel(p - navSel)
  of pStories:
    if view.len > 0: selectStory(p)
  of pRead: readTop = clamp(p, 0, readMax())

proc lastIndex*(): int =
  case focus
  of pSources: nav.high
  of pStories: view.high
  of pRead: readMax()

proc pageRows*(): int =
  case focus
  of pSources: max(1, lyNavRows - 1)
  of pStories: listRows() - 1
  of pRead: max(1, lyReadRows - 2)

proc maxPane*(): Pane = (if showRead and lyReadRows > 0: pRead else: pStories)

proc nextUnread*(dir: int) =
  var i = selPos + dir
  while i >= 0 and i < view.len:
    if not view[i].read:
      selectStory(i)
      return
    i += dir
  msg = "no more unread"

proc openSel*() =
  if selPos < view.len:
    openUrl(db.storyBody(view[selPos].id).url)
    markRead(selPos, true)

proc focusStep*(delta: int) = setFocus(Pane(clamp(ord(focus) + delta, 0, ord(maxPane()))))

proc toggleFold*(all = false) =
  ## `z`: close / open the folder of the selected SOURCES row (a feed selects its folder first, so the selection stays
  ## visible); `Z`: close every folder, or open all when some are closed.
  if all:
    if collapsed.len > 0: collapsed.clear()
    else:
      for f in folderList: collapsed.incl f.id
  else:
    let row = nav[navSel]
    let id = if row.kind == nkFolder: row.id elif row.kind == nkFeed: row.folderId else: 0'i64
    if id == 0: return
    if id in collapsed: collapsed.excl id else: collapsed.incl id
    for i, r in nav:
      if r.kind == nkFolder and r.id == id: navSel = i
  reloadCounts()
  ensureNavVisible()
  rebuildView(0)
  topPos = 0
  savePrefs()

proc fontStep*(delta: int) =
  fontPt = clamp(fontPt + delta, 8, 40)
  applyFont()
  savePrefs()

proc toggleRead*() =
  if selPos < view.len: markRead(selPos, not view[selPos].read)

proc toggleStar*() =
  if selPos < view.len:
    db.toggleStar(view[selPos].id)
    view[selPos].starred = not view[selPos].starred
    reloadCounts()

proc toggleStarredView*() =
  navSel = (if nav[navSel].kind == nkStar: 0 else: 1)
  ensureNavVisible()
  query = ""
  rebuildView(0)

proc sortByTime*() =
  sortCol = scNone
  sortRev = false
  rebuildView()
  savePrefs()
  msg = "sort: time"

proc copyLink*() =
  if selPos < view.len:
    toClipboard(db.storyBody(view[selPos].id).url)
    msg = "link copied"

proc moveChar*(key: char, count: int): bool =
  ## The moves of normal mode (`count` = typed count, 0 = none); false: not a move.
  let n = max(1, count)
  case key
  of 'j': moveSel(n)
  of 'k': moveSel(-n)
  of 'g': gotoSel(if count > 0: count - 1 else: 0)
  of 'G': gotoSel(if count > 0: count - 1 else: lastIndex())
  of 'h': focusStep(-1)
  of 'l': focusStep(1)
  of 'J': stepFeed(n)
  of 'K': stepFeed(-n)
  of 'b':
    if focus == pRead: moveSel(-pageRows())
  of 'n': nextUnread(1)
  of 'N': nextUnread(-1)
  else: return false
  true

proc actionChar*(key: char, count = 0) =
  ## Everything of normal mode that is not a move (`count` = typed count, 0 = none).
  case key
  of 'o':
    if count > 0: openLink(count) else: openSel()
  of 'm': toggleRead()
  of 'M': markViewRead()
  of 'r': markFeedRead(count)
  of 'u':
    unreadOnly = not unreadOnly
    rebuildView()
  of 'e':
    hideEmpty = not hideEmpty
    reloadCounts()
    rebuildView()
  of 's': toggleStar()
  of 'S': toggleStarredView()
  of '/': mode = mSearch
  of ':':
    mode = mCmd
    cmdBuf = ""
  of 'z': toggleFold()
  of 'Z': toggleFold(all = true)
  of 'R': refreshNow()
  of 'p':
    showRead = not showRead
    if not showRead and focus == pRead: focus = pStories
  of 'a': sortBy(scAge)
  of 'f': sortBy(scSource)
  of 't': sortBy(scTitle)
  of 'w': sortByTime()
  of 'y': copyLink()
  of '?': showHelp = true
  of ',': openSettings()
  of '+', '=': fontStep(1)
  of '-': fontStep(-1)
  else: discard

proc normalChar*(ch: int) =
  if ch >= 128: return
  let a = pending.press(chr(ch))
  if a.key == '\0':
    invalidate()                       # shows the count
    return
  msg = ""
  if not moveChar(a.key, a.count): actionChar(a.key, a.count)
  invalidate()

proc pushUtf8*(s: var string, ch: int) =
  if ch < 0x80: s.add char(ch)
  elif ch < 0x800:
    s.add char(0xC0 or (ch shr 6)); s.add char(0x80 or (ch and 0x3F))
  else:
    s.add char(0xE0 or (ch shr 12)); s.add char(0x80 or ((ch shr 6) and 0x3F)); s.add char(0x80 or (ch and 0x3F))

proc popUtf8*(s: var string) =
  while s.len > 0:
    let last = s[^1].ord
    s.setLen(s.len - 1)
    if (last and 0xC0) != 0x80: break

proc searchTyped*() =
  ## Live search; 1-2 letters match too much of the index (60-200 ms), so they wait for the third (or Enter).
  if query.runeLen == 0 or query.runeLen >= 3: rebuildView(0)

proc inputChar*(ch: int) =
  let target = if mode == mSearch: addr query else: addr cmdBuf
  case ch
  of 27:
    if mode == mSearch:
      query = ""
      rebuildView()
    mode = mNormal
  of 13:
    let was = mode
    mode = mNormal
    if was == mCmd:
      let line = cmdBuf
      cmdBuf = ""
      runCmd(line)
    else:
      if query.runeLen in 1 .. 2: rebuildView(0)
      focus = pStories
  of 8:
    if target[].len == 0: mode = mNormal
    else:
      popUtf8(target[])
      if mode == mSearch: searchTyped()
  of 22:   # Ctrl-V (Shift-Insert comes here too): the clipboard on one line
    var text = ""
    for c in fromClipboard():
      if c in {'\r', '\n', '\t'}: text.add ' '
      elif c >= ' ': text.add c
    target[].add text.strip()
    if mode == mSearch: searchTyped()
  else:
    if ch >= 32:
      pushUtf8(target[], ch)
      if mode == mSearch: searchTyped()
  invalidate()

proc escKey*() =
  ## Esc steps back: the search first, then the unread-only filter, then to STORIES.
  if query.len > 0:
    query = ""
    rebuildView()
  elif unreadOnly:
    unreadOnly = false
    rebuildView()
  else: focus = pStories

proc specialKey*(key: Key, n: int): bool =
  ## Arrows, paging, Enter, Esc, Tab, F1, Space (`n`: the typed count, at least 1); false: not handled.
  case key
  of kDown: moveSel(n)
  of kUp: moveSel(-n)
  of kPageDown: moveSel(pageRows())
  of kPageUp: moveSel(-pageRows())
  of kHome: gotoSel(0)
  of kEnd: gotoSel(lastIndex())
  of kEnter:
    if focus == pSources: focus = pStories else: openSel()
  of kEsc: escKey()
  of kTab: setFocus(if focus >= maxPane(): pSources else: succ(focus))
  of kF1: showHelp = true
  of kLeft: focusStep(-1)
  of kRight: focusStep(1)
  of kSpace:
    if focus == pRead: moveSel(pageRows()) else: toggleRead()
  else: return false
  true

proc ctrlLetter*(letter: char): bool =
  ## Ctrl-d / Ctrl-u half pages, Ctrl-f search, Ctrl-l refresh; false: not handled.
  case letter
  of 'D': moveSel(max(1, pageRows() div 2))
  of 'U': moveSel(-max(1, pageRows() div 2))
  of 'F': mode = mSearch
  of 'L': refreshNow()
  else: return false
  true

proc onKeyDown*(key: Key, letter: char): bool =
  ## Returns true when handled.
  if showHelp:
    showHelp = false
    invalidate()
    return true
  if picker.len > 0:
    case key
    of kLetter: return false   # j / k / q come as characters
    of kDown: pickerMove(1)
    of kUp: pickerMove(-1)
    of kEnter: pickerChoose()
    of kEsc: pickerClose()
    else: discard
    invalidate()
    return true
  if mode != mNormal: return false
  if key == kLetter and not ctrlDown(): return false   # plain letters come as characters (counts stay pending)
  if deleting.kind != nkAll:                           # :del asked: Esc, Enter, arrows ... keep the feed
    confirmDelete(false)
    invalidate()
    return true
  let n = max(1, pending.count)
  pending = Pending()
  result = (if key == kLetter: ctrlLetter(letter) else: specialKey(key, n))
  if result: invalidate()
