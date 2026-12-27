## The keyboard: sends a key or character to whatever is open (help, choice list, undo list, input line, delete question)
## or else to the normal mode of input.nim.
##
## Input:  a key with its letter (appKey), a typed character code (appChar), a pane number 1..3 (appFocusPane).
## Output: the changed shared state and a repaint request; appKey: whether the key was used.
import win
import ../state/state, ../model/model, ../input/input, ../undo/undo
import ../commands/commands

proc appKey*(key: Key, letter: char): bool =
  ## A special key was pressed; onKeyDown does the work.
  ## Input:  key: the key; letter: the letter typed with Ctrl or Alt
  ## Output: true: the key was used, the window must not handle it again
  onKeyDown(key, letter)

proc pickerChar(typedChar: int) =
  ## The arrows come through onKeyDown, Enter and Esc too except for a name choice (pickerFill).
  ## Input:  typedChar: character code
  ## Output: the choice moved, taken or closed; a repaint request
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
  ## Input:  typedChar: character code
  ## Output: the choice in the undo list moved or the list closed; a repaint request
  case chr(typedChar)
  of 'j': undoMove(1)
  of 'k': undoMove(-1)
  of 'q': undoClose()
  else: discard
  invalidate()

proc appChar*(typedChar: int) =
  ## A typed character (Esc = 27, Enter = 13, Backspace = 8 included).
  ## Input:  typedChar: character code
  ## Output: passed on to help, choice list, undo list, input line, delete question or normal mode, whichever is active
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
  ## Input:  pane: 1, 2 or 3; other values are clamped
  ## Output: focus, a repaint request; nothing while a window or the input line is open
  if showHelp or picker.len > 0 or undoOpen or mode != mNormal: return
  setFocus(Pane(clamp(pane - 1, 0, ord(maxPane()))))
  invalidate()
