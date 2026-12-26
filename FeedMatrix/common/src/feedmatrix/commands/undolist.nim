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
  if undoLog.len == 0:
    statusMessage = tr("nothing to undo")
    return
  undoOpen = true
  undoSel = 0                          # the list shows the newest change first

proc undoMove*(delta: int) = undoSel = clamp(undoSel + delta, 0, undoLog.high)

proc undoClose*() =
  undoOpen = false
  undoSel = 0

proc undoChoose*() =
  ## Takes back the chosen change only; the newer ones stay.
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
