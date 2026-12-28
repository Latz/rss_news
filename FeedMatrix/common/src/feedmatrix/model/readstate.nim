## One headline read or put on the read-later list, with the counts that follow; leaving the headlines column.
##
## Input:  the index of a headline in view and its new state; a pane (setFocus).
## Output: the state in the database, in view and in the counts of SOURCES; an undo entry for read later.
import std/[sets, sequtils]
import queries/queries
import ../state/state, ../undo/undo
import sources, storylist
import gettext_i18n

useDomain "feedmatrix"

proc shiftFolders(feedFolder: int64, delta: int, crossesZero: var bool): seq[int64] =
  ## Adds `delta` to the unread count of the folder and those above it; returns them.
  ## Input:  feedFolder: the feed's folder, 0 = none; delta: 1 or -1; crossesZero: see shiftUnread
  ## Output: the folders' ids; `crossesZero` set to true when a count reached or left 0
  var folderId = feedFolder
  for step in 0 .. folderList.len:   # `step`: a damaged parent loop cannot hang this
    if folderId == 0: break
    result.add folderId
    var parent = 0'i64
    for folder in folderList.mitems:
      if folder.id == folderId:
        folder.unread += delta
        crossesZero = crossesZero or folder.unread <= 0 or folder.unread == delta
        parent = folder.parent
    folderId = parent

proc countsFeed(row: NavRow, feedId: int64, chain: seq[int64]): bool =
  ## Does the row's unread count include the feed?
  ## Input:  row: a row of SOURCES; feedId: the feed; chain: its folder and those above it
  ## Output: true: ALL, the feed itself, one of its folders, or FEATURED with the feed in it
  case row.kind
  of nkAll: true
  of nkFeed: row.id == feedId
  of nkFolder: row.id in chain
  of nkFeatured: featured(feedId)
  else: false

proc shiftUnread(feedId: int64, delta: int) =
  ## One story of the feed was marked read / unread: the counts follow without reloading every feed (reloadCounts takes
  ## ~30 ms with 5000 feeds). Feed, the folders above it and ALL, in feedList / folderList and in the nav rows.
  ## Input:  feedId: the feed's id; delta: 1 = unread, -1 = read
  ## Output: the counts in feedList, folderList and nav; searchesStale
  var folderId = 0'i64
  var crossesZero = false   # with hideEmpty a row appears / vanishes there: the full reload decides which
  for feed in feedList.mitems:
    if feed.id == feedId:
      feed.unread += delta
      crossesZero = crossesZero or feed.unread <= 0 or feed.unread == delta
      folderId = feed.folderId
  let chain = shiftFolders(folderId, delta, crossesZero)
  for row in nav.mitems:
    if row.countsFeed(feedId, chain): row.unread += delta
  var alertsDone = false
  for row in nav.mitems:
    if row.kind == nkAlerts:
      row.unread = database.unreadAlerts().len
      alertsDone = row.unread == 0
  searchesStale = true
  if crossesZero and hideEmpty or alertsDone: reloadCounts()

proc setLater*(storyIndex: int, at: int64, label: string) =
  ## Puts the story on / takes it off the read-later list; undoable, the count follows.
  ## Input:  storyIndex: index into view; at: unix time, 0 = off the list; label: text of the undo entry
  ## Output: list, store and count changed, an undo entry
  let was = view[storyIndex].later
  pushUndo(UndoEntry(kind: ukLater, id: view[storyIndex].id, stamp: was, label: label))
  database.setLater(view[storyIndex].id, at)
  view[storyIndex].later = at
  later += ord(at > 0) - ord(was > 0)
  for row in nav.mitems:
    if row.kind == nkLater: row.unread = later

proc doneLater*(storyIndex: int) =
  ## The story was read: off the read-later list. Its row stays in the view until the view is built again.
  ## Input:  storyIndex: index into view, may be out of range
  ## Output: see setLater; nothing when it is not on the list
  if storyIndex in 0 ..< view.len and view[storyIndex].later > 0: setLater(storyIndex, 0, tr("read, off later: $1", [view[storyIndex].title]))

proc markRead*(storyIndex: int, isRead: bool, reading = true) =
  ## Marks a headline read or unread, in the list and the store.
  ## `reading` = false: passed over (scrolled off), not read; it stays on the read-later list.
  ## Input:  storyIndex: index into view, may be out of range; isRead: the state; reading: as below
  ## Output: list, store and counts changed; in READ LATER a story read leaves the list
  if reading and isRead and selectedNavIndex < nav.len and nav[selectedNavIndex].kind == nkLater: doneLater(storyIndex)
  if storyIndex notin 0 ..< view.len or view[storyIndex].read == isRead: return
  database.setRead(view[storyIndex].id, isRead)
  view[storyIndex].read = isRead
  shiftUnread(view[storyIndex].feedId, if isRead: -1 else: 1)

proc dropHidden*() =
  ## The headlines `R` marked read leave the list.
  ## Input:  none (hideOnLeave)
  ## Output: view without them, hideOnLeave empty
  if hideOnLeave.len > 0:
    view.keepItIf(it.id notin hideOnLeave)
    hideOnLeave.clear()
    rebuildView()

proc setFocus*(pane: Pane) =
  ## Leaving the headlines column: the selected headline counts as read now, the headlines `R` marked read go.
  ## Input:  pane: the pane that gets the focus
  ## Output: focus, the `V` mark ended, the read state of the headline left
  if pane != pStories: storyMarkId = 0
  if focus == pStories and pane != pStories:
    creditDwell()
    markRead(selectedStoryIndex, true)
    dropHidden()
  focus = pane
