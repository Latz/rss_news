## The picker: a list to choose one entry from (found feeds, fitting names, stale feeds, feeds to delete, a feed's menu).
##
## Input:  the picker's state (entries, selected row, what it is for), a direction, a command line with a part of a name (Tab).
## Output: the choice carried out: feed added, name put into the command line, feed selected or menu action run; the picker closed.
from feedseeker import FoundFeed
import win, feedmenu
import ../cmdline/cmdline
import ../state/state
import adding, deletion, navigation
import gettext_i18n

useDomain "feedmatrix"

proc pickerMove*(delta: int) =
  ## Moves the choice in the picker.
  ## Input:  delta: rows, negative = up
  ## Output: pickerSel, kept inside the list
  pickerSel = clamp(pickerSel + delta, 0, picker.high)

proc pickerClose*() =
  ## Closes the picker without choosing, whatever it was open for.
  ## Input:  none (the picker... variables)
  ## Output: the picker... variables cleared; seekReplace too when found feeds were listed
  picker.setLen(0)
  pickerNote = ""
  pickerSel = 0
  pickerGo = false
  if pickerStories.len > 0:   # as the menu: a running search keeps its state
    pickerStories.setLen(0)
    return
  if pickerDel:   # as the menu: a running search keeps its state
    pickerDel = false
    return
  if pickerMenu.len > 0:   # a search started by :add may still be running: its state stays
    pickerMenu.setLen(0)
    return
  if pickerFill.len > 0:   # Esc on a name choice: back to the command line as it was
    pickerFill = ""
    return
  seekReplace = ""   # Esc: nothing chosen, nothing replaced
  when defined(windows):
    if seekFromStats: seekFromStats = false   # Esc: nothing chosen, no notice

proc openNamePicker*(line: string): bool =
  ## Tab: the typed feed / folder name fits several, so they are offered in the picker; false if it fits one or none.
  ## Input:  line: what is typed after `:`
  ## Output: true: `picker` is open with the names
  let line = if parseCommand(line) == ("language", newSeq[string]()): "language " else: line   # Tab right after the whole name lists them too
  let (at, names) = choices(line, feedTitles, folderNames)
  if names.len < 2: return false
  picker.setLen(0)
  for name in names: picker.add FoundFeed(title: name)
  pickerSel = 0
  pickerFill = line[0 ..< at]
  pickerSite = line[at .. ^1]
  true

proc pickerChoose*() =
  ## Takes the chosen entry: runs the menu's action, goes to the feed, asks about deleting it, fills in the name or adds
  ## the found feed.
  ## Input:  none (picker, pickerSel and what the picker is open for)
  ## Output: the picker closed and the action done
  if pickerMenu.len > 0:
    let action = pickerMenu[pickerSel]
    pickerClose()
    invalidate()   # before the action: a dialog it opens may block
    action()
    return
  if pickerStories.len > 0:   # new alert stories: go to the chosen one
    let id = pickerStories[pickerSel]
    pickerClose()
    goAlertStory(id)
    return
  if pickerGo:   # :stale: go to the chosen feed
    if pickerSel in 0 ..< picker.len:
      let (url, title) = (picker[pickerSel].url, picker[pickerSel].title)
      pickerClose()
      goFeedUrl(url, title)
    return
  if pickerDel:   # :del, right-click Delete feed: the question follows in a menu
    if pickerSel in 0 ..< picker.len:
      let url = picker[pickerSel].url
      pickerClose()
      deleteFeedUrl(url)
    return
  if pickerFill.len > 0:   # a name choice: it takes the typed name's place, the command line stays open
    if pickerSel in 0 ..< picker.len:
      commandText = pickerFill & picker[pickerSel].title & " "
      mode = mCmd
      pickerClose()
    return
  if pickerSel in 0 ..< picker.len:
    let feed = picker[pickerSel]
    let fromStats = when defined(windows): seekFromStats else: false
    let failed = seekReplace
    pickerClose()
    seekReplace = failed
    takeFoundFeed(feed.url, feed.title)
    when defined(windows):
      if fromStats: showNotice(hwnd, tr("Find feed"), statusMessage)
