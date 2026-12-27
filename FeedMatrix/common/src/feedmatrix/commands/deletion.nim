## :del: deleting a feed, folder or saved search, after a question.
##
## Input:  a feed's name or the selected row, the answer (confirmDelete), a feed address (Details window).
## Output: the question in the status line and `deleting`; after a yes the row gone from the database, feeds.json and the feed
##         link, its undo entry, and the selection near its old place. storyCount, keptNote: what the feed holds.
import std/[strutils, sequtils]
import feedlink
import store/store
import win, feedmenu
import ../state/state, ../model/model, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc storyCount*(feedId: int64): int =
  let statement = database.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if statement.step(): result = int(statement.colInt(0))

proc keptNote*(feedId: int64): string =
  ## " (2 starred, 1 read later)": what the delete takes with it that the user chose to keep; "" = nothing.
  let statement = database.prepare("SELECT count(*) FILTER (WHERE starred = 1), count(*) FILTER (WHERE later > 0) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if not statement.step(): return
  let (starredKept, laterKept) = ($statement.colInt(0), $statement.colInt(1))
  if starredKept != "0" and laterKept != "0": result = tr(" ($1 starred, $2 read later)", [starredKept, laterKept])
  elif starredKept != "0": result = tr(" ($1 starred)", [starredKept])
  elif laterKept != "0": result = tr(" ($1 read later)", [laterKept])

proc deleteCmd*(name = "") =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it. `name`: that feed (or saved search) instead of the selected row.
  if name.len > 0:
    var found = false
    for index, navRow in nav:
      if navRow.kind in {nkFeed, nkSearch} and cmpIgnoreCase(navRow.label, name) == 0: selectedNavIndex = index; found = true
    if not found:
      statusMessage = tr("no feed named $1", [name])
      return
  let row = nav[selectedNavIndex]
  case row.kind
  of nkFeed:
    let count = storyCount(row.id)
    # translators: $3 is empty or a note like " (2 starred)"; the text up to the "?" is also asked in a box
    statusMessage = trn("delete feed $1 and its $2 story$3?  y = delete, any other key = keep", "delete feed $1 and its $2 stories$3?  y = delete, any other key = keep",
                        count, row.label, count, keptNote(row.id))
  of nkFolder:
    statusMessage = tr("delete folder $1 (its feeds stay, at the top level)?  y = delete, any other key = keep", [row.label])
  of nkSearch:
    statusMessage = tr("delete search $1 (its stories stay)?  y = delete, any other key = keep", [row.label])
  else:
    statusMessage = tr("select a feed or a folder in SOURCES first")
    return
  deleting = row

proc sameGroup(navRow, row: NavRow): bool =
  ## Both feeds stand under the same row of SOURCES (folder, ⚠ ERRORS, featured).
  navRow.kind == nkFeed and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured and
    (row.inErrors or row.inFeatured or navRow.folderId == row.folderId)

proc isHeaderOf(navRow, row: NavRow): bool =
  if row.inErrors: navRow.kind == nkErrors
  elif row.inFeatured: navRow.kind == nkFeatured
  else: navRow.kind == nkFolder and navRow.id == row.folderId

proc selectNear(row: NavRow, at: int) =
  ## Selects what stands where the deleted feed `row` was (index `at`).
  if at < nav.len and nav[at].sameGroup(row): selectedNavIndex = at   # the next feed of the group moved up into the row
  else:
    for index in countdown(min(at, nav.len) - 1, 0):   # else the one before it, else the group's own row
      if nav[index].sameGroup(row) or nav[index].isHeaderOf(row):
        selectedNavIndex = index
        break
  ensureNavVisible()

proc confirmDelete*(yes: bool) =
  let row = deleting
  deleting = NavRow()
  if not yes:
    statusMessage = tr("nothing deleted")
    return
  var at = -1   # where the deleted feed's row was: the selection stays in its group (folder or ⚠ ERRORS)
  case row.kind
  of nkFeed:
    for index, navRow in nav:
      if navRow.kind == nkFeed and navRow.id == row.id and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured: at = index
    recordFeedDelete(row.id, row.url, tr("deleted feed $1", [row.label]))
    database.exec("DELETE FROM feed WHERE id = " & $row.id)   # its stories go with it (as the settings window does)
    linkRemoveFeed(row.url)
    statusMessage = tr("deleted feed $1", [row.label])
  of nkFolder:
    recordFolderDelete(row.id, tr("deleted folder $1", [row.label]))
    database.deleteFolder(row.id)
    statusMessage = tr("deleted folder $1 (its feeds stay, at the top level)", [row.label])
  of nkSearch:
    savedSearches.keepItIf(it.id != row.id)
    statusMessage = tr("deleted search $1", [row.label])
    savePrefs()
  else: return
  selectedNavIndex = 0
  reloadCounts()
  if at >= 0: selectNear(row, at)
  rebuildView(0)
  writeFeedsFile()

proc deleteFeedUrl*(url: string) =
  ## The Details window's "Delete feed": that feed is selected and deleted after a yes (undo brings it back).
  for index, navRow in nav:
    if navRow.kind == nkFeed and navRow.url == url:
      selectedNavIndex = index
      deleteCmd()
      if deleting.kind != nkAll: confirmDelete(askYesNo(statusMessage.split("?")[0] & "?"))
      invalidate()
      return

when defined(windows): feedmenu.deleteFeed = deleteFeedUrl
