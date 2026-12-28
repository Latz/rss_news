## Keys that are no characters: arrows, paging, Enter, Esc, Tab, F keys, Ctrl with a letter; also in picker and undo list.
##
## Input:  a key with its letter (onKeyDown), the repeat count, and what is open in the shared state.
## Output: the key's effect and a repaint request; whether the key was handled.
import win
from ../prefs/prefs import DefaultPt
from reader2/settings import Densities
import ../cmdline/cmdline, ../state/state, ../model/model, ../fetching/fetching, ../commands/commands, ../undo/undo
import moving, actions, inputline

proc escKey*() =
  ## Esc steps back: `V` marking first, then the search, then to STORIES.
  ## Input:  none (the shared state)
  ## Output: the mark or the search ended, or the focus on STORIES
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
  ## Input:  key: the key; repeatCount: rows for the arrows
  ## Output: true: the key is done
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
  ## Input:  key: the key
  ## Output: true: the key is done
  case key
  of kTab: setFocus(if focus >= maxPane(): pSources else: succ(focus))
  of kBackTab: setFocus(if focus == pSources: maxPane() else: pred(focus))
  of kLeft: focusStep(-1)
  of kRight: focusStep(1)
  else: return false
  true

proc specialKey*(key: Key, repeatCount: int): bool =
  ## Arrows, paging, Enter, Esc, Tab, F keys, Space / Shift-Space (`repeatCount`: the typed count, at least 1); false: not handled.
  ## Input:  key: the key; repeatCount: as above
  ## Output: true: the key is done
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
  ## Input:  letter: the capital letter or digit; count: lines for Ctrl-e / Ctrl-y
  ## Output: true: the key is done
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
  ## A special key while the picker is open.
  ## Input:  key: the key
  ## Output: false: it comes as a character too and is handled there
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
  ## A special key while the undo list is open.
  ## Input:  key: the key
  ## Output: false: it comes as a character too and is handled there
  case key
  of kLetter: return false   # j / k / q come as characters
  of kDown: undoMove(1)
  of kUp: undoMove(-1)
  of kEnter: undoChoose()
  of kEsc: undoClose()
  else: discard
  invalidate()
  true

proc keyInInputLine(key: Key): bool =
  ## A special key while / or : is typed: Up / Down recall what was entered before.
  ## Input:  key: the key
  ## Output: true: the key is done
  result = key in {kUp, kDown}
  if result:
    historyKey(if key == kUp: -1 else: 1)
    invalidate()

proc keyInPanes(key: Key, letter: char): bool =
  ## A special key or Ctrl + letter while nothing is open; after `:del` asked it keeps the feed.
  ## Input:  key: the key; letter: the letter for kLetter
  ## Output: true: the key is done
  if key == kLetter and not ctrlDown(): return false   # plain letters come as characters (counts stay pending)
  if deleting.kind != nkAll:                           # :del asked: Esc, Enter, arrows ... keep the feed
    confirmDelete(false)
    result = true
  else:
    let repeatCount = max(1, pending.count)
    pending = Pending()
    result = (if key == kLetter: ctrlLetter(letter, repeatCount) else: specialKey(key, repeatCount))
  if result: invalidate()

proc onKeyDown*(key: Key, letter: char): bool =
  ## A special key or Ctrl + letter was pressed; what is open (help, picker, undo list, input line, delete question) gets
  ## it first.
  ## Returns true when handled.
  ## Input:  key: the key; letter: the letter for kLetter
  ## Output: the key's action, a repaint request
  if showHelp:
    showHelp = false
    invalidate()
    result = true
  elif picker.len > 0: result = keyInPicker(key)
  elif undoOpen: result = keyInUndoWindow(key)
  elif mode != mNormal: result = keyInInputLine(key)
  else: result = keyInPanes(key, letter)
