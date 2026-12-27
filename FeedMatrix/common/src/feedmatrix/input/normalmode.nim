## Normal mode: which character does what, also for the buttons of mouse mode.
##
## Input:  a typed character code (normalChar; counts are collected in `pending`), a key with its count, a button's key.
## Output: the move, action or mode change carried out, a repaint request.
from std/strutils import strip, rfind
import win
import ../cmdline/cmdline, ../state/state, ../model/model, ../readtext/readtext, ../fetching/fetching, ../commands/commands
import moving, actions
import gettext_i18n

useDomain "feedmatrix"

proc storyChar(key: char, count: int): bool =
  ## The keys that act on headlines or on the text read; false: another key.
  ## Input:  key: the character; count: the typed count, 0 = none
  ## Output: true: the key is done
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
  ## Input:  key: the character
  ## Output: true: the key is done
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
  ## Input:  key: the character; count: as above
  ## Output: what the key does; unknown keys are ignored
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
  ## Input:  key: the button's key
  ## Output: what the button does, a repaint request
  statusMessage = ""
  pending = Pending()
  case key
  of RefreshKey: refreshNow()
  of AddKey:
    mode = mCmd
    commandText = "add "
  of DelKey: askDelete()
  of UndoKey: openUndo()
  of ModeKey: setMouseMode(not mouseMode)
  of 'j', 'k':   # previous / next headline, whatever pane has the focus
    setFocus(pStories)
    discard moveChar(key, 0)
  else:
    if not moveChar(key, 0): actionChar(key)
  invalidate()

proc normalChar*(typedChar: int) =
  ## A character typed in normal mode: collects the count, then acts on the key.
  ## Input:  typedChar: character code, 128 and above are ignored
  ## Output: `pending`, or what the key does; a repaint request
  if typedChar >= 128: return
  let pressed = pending.press(chr(typedChar))
  if pressed.key == '\0':
    invalidate()                       # shows the count
    return
  statusMessage = ""
  if not moveChar(pressed.key, pressed.count): actionChar(pressed.key, pressed.count)
  invalidate()
