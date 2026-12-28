## Many headlines at once: read, starred or read later for a range, the list, or a whole feed or folder.
##
## Input:  a range of view, the index of a clicked headline, a number of days (markFeedRead).
## Output: the state in the database and in view, the counts reloaded, one undo entry per call, a status message.
import std/sets
import store/store, queries/queries
import ../state/state, ../undo/undo
import sources, storylist
import gettext_i18n

useDomain "feedmatrix"

proc markedCountText(count: int, isRead: bool): string =
  ## The message after marking.
  ## Input:  count: the number of headlines; isRead: read or unread
  ## Output: the text
  if isRead: tr("marked $1 read", [$count]) else: tr("marked $1 unread", [$count])

proc setReadRange(range: Slice[int], isRead: bool): tuple[changed, laters: int] =
  ## Marks the headlines of `range` read / unread in one undo step. In READ LATER read also takes them off the list.
  ## Input:  range: indexes into view; isRead: the state to set
  ## Output: changed: headlines changed; laters: those taken off the read-later list
  var changed: seq[int64]
  var laters: seq[(int64, int64)]
  let inLater = isRead and selectedNavIndex < nav.len and nav[selectedNavIndex].kind == nkLater
  database.exec("BEGIN")
  for index in range:
    if view[index].read != isRead:
      database.setRead(view[index].id, isRead)
      view[index].read = isRead
      changed.add view[index].id
    if inLater and view[index].later > 0:
      laters.add (view[index].id, view[index].later)
      database.setLater(view[index].id, 0)
      view[index].later = 0
  database.exec("COMMIT")
  reloadCounts()
  if changed.len > 0 or laters.len > 0:
    pushUndo(UndoEntry(kind: ukRead, ids: changed, flag: not isRead, laters: laters,
                       label: (if laters.len > 0: tr("marked $1 read, $2 off later", [$changed.len, $laters.len]) else: markedCountText(changed.len, isRead))))
  (changed.len, laters.len)

proc markViewRead*() =
  ## :read: marks every headline listed read.
  ## In READ LATER this also empties the list (read = done), in one undo step.
  ## Input:  none (view)
  ## Output: list and store changed, an undo entry, statusMessage
  let done = setReadRange(0 .. view.high, true)
  statusMessage = if done.laters > 0: tr("marked $1 read, $2 off read later", [$view.len, $done.laters]) else: markedCountText(view.len, true)

proc toggleReadRange*(range: Slice[int]) =
  ## Any unread one: all read; else all unread.
  ## Input:  range: indexes into view
  ## Output: list and store changed, an undo entry, statusMessage
  var isRead = false
  for index in range:
    if not view[index].read: isRead = true
  let done = setReadRange(range, isRead)
  statusMessage = markedCountText(done.changed, isRead)

proc toggleStarRange*(range: Slice[int]) =
  ## Any without a star: all get one; else all lose it. One undo step.
  ## Input:  range: indexes into view
  ## Output: list and store changed, an undo entry, statusMessage
  var on = false
  for index in range:
    if not view[index].starred: on = true
  var changed: seq[int64]
  database.exec("BEGIN")
  for index in range:
    if view[index].starred != on:
      database.toggleStar(view[index].id)
      view[index].starred = on
      changed.add view[index].id
  database.exec("COMMIT")
  reloadCounts()
  statusMessage = if on: tr("starred $1", [$changed.len]) else: tr("unstarred $1", [$changed.len])
  if changed.len > 0: pushUndo(UndoEntry(kind: ukStar, ids: changed, label: statusMessage))

proc toggleLaterRange*(range: Slice[int]) =
  ## Any not on the read-later list: all go on it; else all leave it. One undo step.
  ## Input:  range: indexes into view
  ## Output: list and store changed, an undo entry, statusMessage
  var on = false
  for index in range:
    if view[index].later == 0: on = true
  let at = if on: nowUnix() else: 0'i64
  var changed: seq[(int64, int64)]
  database.exec("BEGIN")
  for index in range:
    if (view[index].later > 0) != on:
      changed.add (view[index].id, view[index].later)
      database.setLater(view[index].id, at)
      view[index].later = at
  database.exec("COMMIT")
  reloadCounts()
  statusMessage = if on: tr("read later: $1", [$changed.len]) else: tr("off later: $1", [$changed.len])
  if changed.len > 0: pushUndo(UndoEntry(kind: ukLater, laters: changed, label: statusMessage))

proc markReadAbove*(storyIndex: int) =
  ## A click on a headline: the unread ones above it were passed over, they count as read (one undo step).
  ## Input:  storyIndex: index into view of the clicked headline
  ## Output: list and store changed, an undo entry, statusMessage; nothing when all were read
  var changed: seq[int64]
  database.exec("BEGIN")
  for index in 0 ..< min(storyIndex, view.len):
    if not view[index].read:
      database.setRead(view[index].id, true)
      view[index].read = true
      changed.add view[index].id
  database.exec("COMMIT")
  if changed.len > 0:
    reloadCounts()
    statusMessage = tr("marked $1 above read", [$changed.len])
    pushUndo(UndoEntry(kind: ukRead, ids: changed, label: statusMessage))

proc markRowRead(row: NavRow, olderThan: int64): seq[int64] =
  ## Marks the feed, folder, ALERTS or saved search `row` (else all feeds) read, with `olderThan` > 0 only what is older; returns the stories
  ## that were unread.
  ## Input:  row: the row; olderThan: unix time, 0 = all
  ## Output: the ids of the stories, for the undo entry
  if row.kind == nkAlerts:
    result = database.unreadAlerts(olderThan)
    database.exec("BEGIN")
    for id in result: database.setRead(id)
    database.exec("COMMIT")
    return
  let feedId = if row.kind == nkFeed: row.id else: 0
  let folderId = if row.kind == nkFolder: row.id else: 0
  result = database.unreadIds(feedId, olderThan, folderId, searchMatch(row))
  database.markAllRead(feedId, olderThan, folderId, searchMatch(row))

proc showRead(cutoff: int64) =
  ## The listed stories older than `cutoff` stay listed (as read) until the headlines column is left.
  ## Input:  cutoff: unix time
  ## Output: `read` in view; with unreadOnly also hideOnLeave
  for story in view.mitems:
    if story.read or story.published >= cutoff: continue
    story.read = true
    if unreadOnly: hideOnLeave.incl story.id

proc markFeedRead*(days = 0) =
  ## The selected feed, folder, saved search or ALL and every headline in it (also those beyond the list limit). With days > 0 (`7R`):
  ## only what is older than that.
  ## Input:  days: as above, 0 = all
  ## Output: list and store changed, an undo entry, statusMessage
  let row = nav[selectedNavIndex]
  if row.kind notin {nkAll, nkFolder, nkFeed, nkSearches, nkSearch, nkAlerts}:
    statusMessage = tr("select a feed or folder")
    return
  let cutoff = if days > 0: nowUnix() - int64(days) * 86400 else: 0'i64
  let changed = markRowRead(row, cutoff)
  let label = if days > 0: tr("marked $1 read (older than $2 d)", [$changed.len, $days])
              else: tr("marked $1 read in $2", [$changed.len, row.label])
  statusMessage = if days > 0: trn("marked read: older than $1 day", "marked read: older than $1 days", days, days) else: label
  if changed.len > 0: pushUndo(UndoEntry(kind: ukRead, ids: changed, label: label))
  showRead(if days > 0: cutoff else: high(int64))
  reloadCounts()
  rebuildView()
