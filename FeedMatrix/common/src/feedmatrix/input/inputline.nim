## Typing in the `:` and `/` line: characters, erasing, history, Tab, Enter, live search.
##
## Input:  a typed character code (inputChar), a direction in the history (historyKey); the clipboard on Ctrl-V.
## Output: commandText or query in the shared state; on Enter the command run or the search done or saved (`/words > name`), the line in its history.
from std/unicode import runeLen
from std/strutils import strip, split, rfind
import win
import ../cmdline/cmdline, ../state/state, ../model/model, ../commands/commands

proc pushUtf8*(text: var string, typedChar: int) =
  ## Appends a typed character.
  ## Input:  text: the line; typedChar: character code up to 0xFFFF
  ## Output: `text` with the character as UTF-8
  if typedChar < 0x80: text.add char(typedChar)
  elif typedChar < 0x800:
    text.add char(0xC0 or (typedChar shr 6)); text.add char(0x80 or (typedChar and 0x3F))
  else:
    text.add char(0xE0 or (typedChar shr 12)); text.add char(0x80 or ((typedChar shr 6) and 0x3F)); text.add char(0x80 or (typedChar and 0x3F))

proc popUtf8*(text: var string) =
  ## Removes the last character, all its UTF-8 bytes.
  ## Input:  text: the line, may be empty
  ## Output: the shortened `text`
  while text.len > 0:
    let last = text[^1].ord
    text.setLen(text.len - 1)
    if (last and 0xC0) != 0x80: break

proc searchTyped*() =
  ## Live search; 1-2 letters match too much of the index (60-200 ms), so they wait for the third (or Enter).
  ## From the third letter on the search waits for a pause in typing (SearchDelayMs; FTS over 100 000 stories takes 25-45 ms).
  ## Input:  none (query)
  ## Output: the list rebuilt, or SearchTimer set or stopped
  if query.runeLen == 0:
    killTimer(SearchTimer)
    rebuildView(0)
  elif query.runeLen >= 3: setTimer(SearchTimer, SearchDelayMs)   # a running timer restarts
  else: killTimer(SearchTimer)

proc historyKey*(dir: int) =
  ## Up / Down in the `:` or `/` line: older / newer entries starting with what was typed.
  ## Input:  dir: -1 = older, 1 = newer
  ## Output: the input line's text, historyAt, historyDraft; the search follows
  let target = if mode == mSearch: addr query else: addr commandText
  let history = if mode == mSearch: addr searchHistory else: addr cmdHistory
  if historyAt < 0:
    historyAt = history[].len
    historyDraft = target[]
  historyAt = historyStep(history[], historyDraft, historyAt, dir)
  target[] = if historyAt < history[].len: history[][historyAt] else: historyDraft
  if mode == mSearch: searchTyped()

proc textChanged() =
  ## The text of the input line changed: a search follows it.
  ## Input:  none (mode, query)
  ## Output: see searchTyped; nothing for a `:` line
  if mode == mSearch: searchTyped()

proc enterLine() =
  ## Enter in the `:` or `/` line.
  ## Input:  none (mode, commandText, query)
  ## Output: the command run, or the search finished or saved; the line in its history, normal mode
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
    focus = pStories
    let typed = splitSearch(query)
    if typed.save: saveSearch(typed.words, typed.name)
    elif query.runeLen > 0: rebuildView(0)

proc clipboardLine(): string =
  ## The clipboard on one line.
  ## Input:  none (the clipboard)
  ## Output: its text, line breaks and tabs as spaces, without other control characters
  for character in fromClipboard():
    if character in {'\r', '\n', '\t'}: result.add ' '
    elif character >= ' ': result.add character
  result = result.strip()

proc eraseChar(target: var string) =
  ## Backspace; on an empty line it leaves the input.
  ## Input:  target: the input line's text
  ## Output: the shortened text, or normal mode
  if target.len == 0:
    mode = mNormal
    return
  popUtf8(target)
  textChanged()

proc inputChar*(typedChar: int) =
  ## A character typed in the `:` or `/` line.
  ## Input:  typedChar: character code; control codes for Esc, Enter, Tab, Backspace, Ctrl-U, Ctrl-W and Ctrl-V
  ## Output: the line changed, completed, run or left; a repaint request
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
