## The undo list: open it, move in it, take one change back.
##
## Input:  the recorded changes (undoLog), a direction, the selected entry.
## Output: the change taken back in the database, feeds.json and the feed link, its entry gone from the list, a status message.
import feedlink
import win
import ../state/state, ../model/model, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc openUndo*() =
  ## Ctrl-z: opens the list of the last changes.
  ## Input:  none (undoLog)
  ## Output: undoOpen with the newest chosen, or statusMessage when the list is empty
  if undoLog.len == 0:
    statusMessage = tr("nothing to undo")
    return
  undoOpen = true
  undoSel = 0                          # the list shows the newest change first

proc undoMove*(delta: int) =
  ## Moves the choice in the undo list.
  ## Input:  delta: rows, negative = up
  ## Output: undoSel, kept inside the list
  undoSel = clamp(undoSel + delta, 0, undoLog.high)

proc undoClose*() =
  ## Closes the undo list.
  ## Input:  none
  ## Output: undoOpen, undoSel
  undoOpen = false
  undoSel = 0

proc undoChoose*() =
  ## Takes back the chosen change only; the newer ones stay.
  ## Input:  none (undoLog, undoSel)
  ## Output: the change taken back in the store, the lists and files brought up to date, statusMessage
  let index = undoLog.high - undoSel
  if index notin 0 ..< undoLog.len: return
  let entry = undoLog[index]
  undoClose()
  let problem = restoreEntry(entry)
  dropUndo(index)
  if problem.len > 0:
    statusMessage = tr("cannot undo ($1): $2", [entry.label, problem])
    return
  statusMessage = tr("undone: $1", [entry.label])
  reloadCounts()
  if entry.kind == ukAddFeed: linkRemoveFeed(entry.text)
  elif entry.kind == ukDelFeed:
    for feed in feedList:
      if feed.id == entry.id: linkAddFeed(feed.url, feed.title)
  selectedNavIndex = clamp(selectedNavIndex, 0, nav.high)
  rebuildView(0)
  if entry.kind in {ukRename, ukAddFeed, ukAddFolder, ukDelFeed, ukDelFolder, ukMove}: writeFeedsFile()
  invalidate()
