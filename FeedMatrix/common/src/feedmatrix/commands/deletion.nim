## :del: deleting a feed, folder or saved search, after a question.
##
## Input:  a feed's name or the selected row, the answer (confirmDelete), a feed address (Details window).
## Output: the question in the status line and `deleting`, or first the picker if several feeds have the name (offerTwins); after a yes the row gone from the database, feeds.json and the feed
##         link, its undo entry, and the selection near its old place. storyCount, keptNote: what the feed holds.
import std/[strutils, sequtils]
import feedlink
from feedseeker import FoundFeed
import store/store
import win, feedmenu
import ../state/state, ../model/model, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc storyCount*(feedId: int64): int =
  ## How many stories of a feed the store holds.
  ## Input:  feedId: the feed's id
  ## Output: the number, 0 for an unknown feed
  let statement = database.prepare("SELECT count(*) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if statement.step(): result = int(statement.colInt(0))

proc keptNote*(feedId: int64): string =
  ## " (2 starred, 1 read later)": what the delete takes with it that the user chose to keep; "" = nothing.
  ## Input:  feedId: the feed's id
  ## Output: the note with a leading space, "" = nothing
  let statement = database.prepare("SELECT count(*) FILTER (WHERE starred = 1), count(*) FILTER (WHERE later > 0) FROM story WHERE feed_id = ?1")
  defer: finalize(statement)
  statement.bindInt(1, feedId)
  if not statement.step(): return
  let (starredKept, laterKept) = ($statement.colInt(0), $statement.colInt(1))
  if starredKept != "0" and laterKept != "0": result = tr(" ($1 starred, $2 read later)", [starredKept, laterKept])
  elif starredKept != "0": result = tr(" ($1 starred)", [starredKept])
  elif laterKept != "0": result = tr(" ($1 read later)", [laterKept])

proc askAbout(row: NavRow) =
  ## The question in the status line; `deleting` waits for the answer.
  ## Input:  row: the row of SOURCES to delete
  ## Output: statusMessage; `deleting` = row for a feed, folder or saved search
  case row.kind
  of nkFeed:
    let count = storyCount(row.id)
    # translators: $3 is empty or a note like " (2 starred)"; the text up to the "?" is also the title of a menu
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

proc deleteCmd*(name = "") =
  ## Asks first; `y` deletes (confirmDelete), any other key keeps it. `name`: that feed (or saved search) instead of the selected row.
  ## Input:  name: as above, "" = the selected row
  ## Output: the question asked (askAbout), or statusMessage when there is no such feed
  if name.len > 0:
    var found = false
    for index, navRow in nav:
      if navRow.kind in {nkFeed, nkSearch} and cmpIgnoreCase(navRow.label, name) == 0: selectedNavIndex = index; found = true
    if not found:
      statusMessage = tr("no feed named $1", [name])
      return
  askAbout(nav[selectedNavIndex])

proc deleteByUrl(url: string) =
  ## Asks about the feed with this (unique) address, selected if SOURCES shows it.
  ## Input:  url: the feed's address
  ## Output: the question asked (askAbout), or statusMessage when there is no such feed
  proc isIt(navRow: NavRow): bool =
    ## This row is the feed looked for.
    ## Input:  navRow: a row of SOURCES
    ## Output: true: a feed with the address `url`
    navRow.kind == nkFeed and navRow.url == url
  if not nav[selectedNavIndex].isIt:   # else it stays: the feed may also stand in FEATURED or ERRORS
    let index = nav.findIt(it.isIt)
    if index < 0:   # hidden: nothing unread, or in a folded folder
      for feed in feedList:
        if feed.url == url:
          askAbout(NavRow(kind: nkFeed, id: feed.id, folderId: feed.folderId, label: feed.title, url: feed.url))
          return
      statusMessage = tr("no feed named $1", [url])
      return
    selectedNavIndex = index
  askAbout(nav[selectedNavIndex])

proc offerTwins*(name: string, feedId: int64): bool =
  ## Several feeds with that name (hidden ones too): the picker lists them with folder and address, feed `feedId` preselected.
  ## False: there is only one, or none.
  ## Input:  name: the title, case ignored; feedId: the feed to preselect, 0 = none
  ## Output: true: `picker` is open with the feeds
  let twins = feedList.filterIt(cmpIgnoreCase(it.title, name) == 0)
  if twins.len < 2: return false
  picker.setLen(0)
  for feed in twins:
    let folders = folderList.filterIt(it.id == feed.folderId)
    picker.add FoundFeed(title: feed.title, url: feed.url, kind: (if folders.len > 0: folders[0].name else: "-"))
  pickerSel = max(0, twins.findIt(it.id == feedId))
  pickerDel = true
  pickerSite = name
  true

proc delCmd*(args: seq[string]) =
  ## :del [<name>]
  ## Input:  args: the words of the name, may be empty
  ## Output: the picker opened or the question asked; statusMessage
  let selected = nav[selectedNavIndex]
  let feedId = if selected.kind == nkFeed: selected.id else: 0
  let name = if args.len == 0 and feedId != 0: selected.label else: args.join(" ")
  if name.len == 0 or not offerTwins(name, feedId): deleteCmd(args.join(" "))

proc sameGroup(navRow, row: NavRow): bool =
  ## Both feeds stand under the same row of SOURCES (folder, ⚠ ERRORS, featured).
  ## Input:  navRow, row: two rows of SOURCES
  ## Output: true: `navRow` is a feed of the same group
  navRow.kind == nkFeed and navRow.inErrors == row.inErrors and navRow.inFeatured == row.inFeatured and
    (row.inErrors or row.inFeatured or navRow.folderId == row.folderId)

proc isHeaderOf(navRow, row: NavRow): bool =
  ## This row is the folder or group a feed stands under.
  ## Input:  navRow: a row of SOURCES; row: the feed's row
  ## Output: true: it is the feed's folder, ERRORS or FEATURED row
  if row.inErrors: navRow.kind == nkErrors
  elif row.inFeatured: navRow.kind == nkFeatured
  else: navRow.kind == nkFolder and navRow.id == row.folderId

proc selectNear(row: NavRow, at: int) =
  ## Selects what stands where the deleted feed `row` was (index `at`).
  ## Input:  row: the deleted feed's row; at: the index it had in nav
  ## Output: selectedNavIndex, scrolled into view
  if at < nav.len and nav[at].sameGroup(row): selectedNavIndex = at   # the next feed of the group moved up into the row
  else:
    for index in countdown(min(at, nav.len) - 1, 0):   # else the one before it, else the group's own row
      if nav[index].sameGroup(row) or nav[index].isHeaderOf(row):
        selectedNavIndex = index
        break
  ensureNavVisible()

proc confirmDelete*(yes: bool) =
  ## The answer to the delete question.
  ## Input:  yes: true = delete what `deleting` names
  ## Output: the feed, folder or saved search deleted (undo entry for the first two), lists and files brought up to date,
  ##         statusMessage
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
  if row.kind != nkFeed or at >= 0: selectedNavIndex = 0   # a feed hidden in SOURCES: the selection stays
  reloadCounts()
  if at >= 0: selectNear(row, at)
  rebuildView(0)
  writeFeedsFile()

proc askInMenu() =
  ## The question of `deleting` as a menu like the right-click one, in the middle of the window (a caller may set another place).
  ## A feed's address is shown too: several feeds may have the same title.
  ## Input:  none (deleting, statusMessage)
  ## Output: `picker` / `pickerMenu` with yes and no; `deleting` cleared until yes is chosen
  if deleting.kind == nkAll: return
  let row = deleting
  deleting = NavRow()   # the menu asks, not the status line
  pickerSite = statusMessage.rsplit("?", maxsplit = 1)[0] & "?"   # the last "?": a title may contain one
  pickerNote = row.url
  statusMessage = ""
  picker = @[FoundFeed(title: tr("Yes, delete")), FoundFeed(title: tr("No, keep"))]
  pickerMenu = @[
    proc () =
      deleting = row
      confirmDelete(true),
    proc () = confirmDelete(false)]
  pickerSel = 0
  pickerFill = ""
  pickerGo = false
  pickerDel = false
  (pickerMenuX, pickerMenuY) = (-1'f32, -1'f32)

proc askDelete*() =
  ## Deletes the selected row after a yes in a menu.
  ## Input:  none (the selected row of SOURCES)
  ## Output: the menu open, or statusMessage when the row cannot be deleted
  deleteCmd()
  askInMenu()

proc deleteFeedUrl*(url: string) =
  ## "Delete feed" of the right-click menu and the Details window, a feed chosen in the picker: deleted after a yes in a menu (undo brings it back).
  ## Input:  url: the feed's address
  ## Output: the menu open, a repaint request
  deleteByUrl(url)
  askInMenu()
  invalidate()

when defined(windows): feedmenu.deleteFeed = deleteFeedUrl
