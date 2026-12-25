## The SOURCES tree and the STORIES list: counts, sorting, selection, read state.
import std/[strutils, tables, sets, algorithm, sequtils, times]
from std/unicode import runeLen
import store, queries, grid
import gfx
import state, undo, language
from cmdline import categoryNames
from win import invalidate
import gettext_i18n

useDomain "feedmatrix"

proc currentId*(): int64 = (if selectedStoryIndex < view.len: view[selectedStoryIndex].id else: 0)

proc markedCount(condition: string): int =
  ## `condition` must be word for word the one of a partial index (story_starred, story_later): else the whole table is read.
  let statement = database.prepare("SELECT count(*) FROM story WHERE " & condition)
  defer: finalize(statement)
  if statement.step(): result = int(statement.colInt(0))

proc starredCount*(): int = markedCount("starred = 1")

proc feedRow(feed: FeedInfo, depth: int): NavRow =
  NavRow(kind: nkFeed, id: feed.id, folderId: feed.folderId, depth: depth, label: feed.title, url: feed.url,
         unread: feed.unread, failed: feed.error.len > 0)

proc feedsByFolder(): Table[int64, seq[int]] =
  ## Indexes into feedList for each folder id.
  for index, feed in feedList: result.mgetOrPut(feed.folderId, @[]).add index
  if rankFeeds:   # used most first; feedList is alphabetical, so equal ranks keep that order
    for list in result.mvalues:
      list.sort(proc (first, second: int): int =
        result = cmp(rankSnap.getOrDefault(feedList[second].id), rankSnap.getOrDefault(feedList[first].id))
        if result == 0: result = cmp(first, second))

proc addFolderRow(folder: FolderInfo, depth: int, keep: (NavKind, int64), seen: var HashSet[int64]): bool =
  ## Appends the folder's row unless it is hidden; true when what is in it follows below.
  if seen.containsOrIncl(folder.id): return false
  # unread-only view: a folder's count covers everything below, so 0 means no feed with unread; the selected row stays
  if hideEmpty and folder.unread == 0 and keep != (nkFolder, folder.id): return false
  let folded = folder.id in collapsed
  nav.add NavRow(kind: nkFolder, id: folder.id, folderId: folder.id, depth: depth, label: folder.name, unread: folder.unread,
                 folded: folded)
  not folded

proc addTreeRows*(keep: (NavKind, int64)) =
  ## Appends the folders (open unless in `collapsed`) with their feeds below to `nav`, walked with a stack (reader2's buildTree).
  ## With hideEmpty, rows without unread are left out, except `keep`, the selected one.
  var subfolders = initTable[int64, seq[int]]()
  for index, folder in folderList: subfolders.mgetOrPut(folder.parent, @[]).add index
  let feedsIn = feedsByFolder()
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    # the stack pops what was pushed last first: inside a folder its subfolders come before its feeds, but the feeds
    # without a folder (parent 0) are listed above all folders
    proc pushFeeds() =
      for childIndex in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][childIndex], depth)
    proc pushFolders() =
      for childIndex in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (true, subfolders[parent][childIndex], depth)
    if parent == 0:
      pushFolders()
      pushFeeds()
    else:
      pushFeeds()
      pushFolders()
  pushLevel(0, 0)
  var seen = initHashSet[int64]()   # a damaged parent loop cannot repeat folders forever
  while stack.len > 0:
    let todo = stack.pop()
    if todo.folder:
      let folder = folderList[todo.index]
      if folder.addFolderRow(todo.depth, keep, seen): pushLevel(folder.id, todo.depth + 1)
    else:
      let feed = feedList[todo.index]
      if hideEmpty and feed.unread == 0 and keep != (nkFeed, feed.id): continue
      var row = feedRow(feed, todo.depth)
      row.ranked = rankFeeds and rankSnap.getOrDefault(feed.id) > 0
      nav.add row

proc sourceKey*(row: NavRow): string =
  ## The row as stored in settings.json (lastSource).
  case row.kind
  of nkAll: "all"
  of nkStar: "starred"
  of nkLater: "later"
  of nkFeatured: "featured"
  of nkErrors: "errors"
  of nkFolder: "folder:" & $row.id
  of nkFeed: "feed:" & $row.id

proc parseSourceKey*(key: string): (NavKind, int64) =
  ## Unknown or broken keys give ALL.
  result = (nkAll, 0'i64)
  let parts = key.split(':')
  if key == "starred": return (nkStar, 0'i64)
  if key == "later": return (nkLater, 0'i64)
  if key == "errors": return (nkErrors, 0'i64)
  if key == "featured": return (nkFeatured, 0'i64)
  if parts.len != 2 or parts[0] notin ["folder", "feed"]: return
  try: result = ((if parts[0] == "folder": nkFolder else: nkFeed), int64(parseBiggestInt(parts[1])))
  except ValueError: discard

proc snapRanks*() =
  ## The order of the feeds follows the ranks as of now; it stays until the next call (start, option switched).
  rankSnap.clear()
  for feed in feedList: rankSnap[feed.id] = feed.rank
  # FEATURED goes by plain use: dividing by story count let 2-story feeds beat busy favourites like HNA
  featuredSnap.clear()
  var best = feedList.filterIt(it.rank >= FeaturedMinRank)
  let share = proc (feed: FeedInfo): float = feed.rank
  best.sort(proc (first, second: FeedInfo): int = cmp(share(second), share(first)))
  for feed in best[0 ..< min(best.len, featuredCount)]: featuredSnap[feed.id] = share(feed)

proc creditDwell*() =
  ## The headline that was selected for DwellSecs (keyboard reading) counts as one use of its feed; mouse picks were credited by the click.
  if selSince > 0 and not selMouse and selectedStoryIndex < view.len and epochTime() - selSince >= DwellSecs:
    database.bumpRank(view[selectedStoryIndex].feedId, nowUnix())
  selSince = 0

proc featured*(feedId: int64): bool =
  ## Listed under ★ FEATURED: rankFeeds is on and the feed is among the best by use per story (as of the last snapshot).
  rankFeeds and feedId in featuredSnap

proc featuredIds*(): seq[int64] =
  for feed in feedList:
    if featured(feed.id): result.add feed.id

proc groupOf(row: NavRow): int = (if row.inErrors: 1 elif row.inFeatured: 2 else: 0)   # a feed can be listed in three places

proc addFeaturedRows(label: string, keep: (NavKind, int64), keepGroup: int) =
  ## ★ FEATURED: the feeds rankFeeds rated up (used most), most used first, foldable like ⚠ ERRORS.
  var featuredFeeds = feedList.filterIt(featured(it.id))
  featuredFeeds.sort(proc (first, second: FeedInfo): int = cmp(featuredSnap.getOrDefault(second.id), featuredSnap.getOrDefault(first.id)))
  if featuredCount <= 0 or (featuredFeeds.len == 0 and keep[0] != nkFeatured): return
  let folded = FeaturedFoldId in collapsed
  var unread = 0
  for feed in featuredFeeds: unread += feed.unread
  nav.add NavRow(kind: nkFeatured, label: label, unread: unread, folded: folded)
  if folded: return
  for feed in featuredFeeds:
    if hideEmpty and feed.unread == 0 and not (keep == (nkFeed, feed.id) and keepGroup == 2): continue   # the selected row is exempt only in its own group
    var row = feedRow(feed, 1)
    row.ranked = true
    row.inFeatured = true
    nav.add row

proc addErrorRows(label: string, keep: (NavKind, int64)) =
  ## ⚠ ERRORS: the feeds whose last fetch failed, as a foldable group (only while there are some, or it is selected).
  let failedFeeds = feedList.filterIt(it.error.len > 0)
  if not showErrors or (failedFeeds.len == 0 and keep[0] != nkErrors): return
  let folded = ErrorsFoldId in collapsed
  nav.add NavRow(kind: nkErrors, label: label, unread: failedFeeds.len, folded: folded)
  if folded: return
  for feed in failedFeeds:
    var row = feedRow(feed, 1)
    row.inErrors = true
    nav.add row

proc selectRow(keep: (NavKind, int64), keepGroup: int) =
  ## A feed listed more than once: the row of the same group wins, else the first.
  selectedNavIndex = 0
  var found = false
  for navIndex, row in nav:
    if row.kind == keep[0] and row.id == keep[1]:
      if not found or groupOf(row) == keepGroup: selectedNavIndex = navIndex
      if groupOf(row) == keepGroup: break
      found = true

proc reloadCounts*() =
  ## Feeds, folders and their unread counts; the selected SOURCES row stays selected while it exists.
  ## The first call (nav still empty) selects the row of the last exit.
  let keep = if selectedNavIndex < nav.len: (nav[selectedNavIndex].kind, nav[selectedNavIndex].id) else: parseSourceKey(lastSource)
  let keepGroup = if selectedNavIndex < nav.len: groupOf(nav[selectedNavIndex]) else: 0
  discard database.markMutedRead(muted)   # new stories (a fetch) with a :mute word count as read before they are counted
  feedList = database.feedInfos(nowUnix())
  feedTitles = feedList.mapIt(it.title)
  if rankFeeds and rankSnap.len == 0: snapRanks()
  folderList = database.folderInfos(feedList)
  folderNames = folderList.mapIt(it.name)
  starred = starredCount()
  later = markedCount("later > 0")
  var total = 0
  for feed in feedList: total += feed.unread
  let names = categoryNames()
  nav = @[NavRow(kind: nkAll, label: names[ord(nkAll)], unread: total), NavRow(kind: nkStar, label: "★ " & names[ord(nkStar)], unread: starred),
         NavRow(kind: nkLater, label: "» " & names[ord(nkLater)], unread: later)]
  addFeaturedRows("★ " & names[ord(nkFeatured)], keep, keepGroup)
  addErrorRows("⚠ " & names[ord(nkErrors)], keep)
  addTreeRows(if keepGroup == 0: keep else: (nkAll, 0'i64))   # selected in FEATURED / ERRORS: the tree copy needs no exemption
  selectRow(keep, keepGroup)

proc recomputeHeat*() =
  heatMap = database.heat(nowUnix())
  for hour in 0 ..< grid.Hours: storiesPerHour[hour] = 0
  for counts in heatMap.counts.values:
    for hour in 0 ..< grid.Hours: storiesPerHour[hour] += counts[hour]

proc storyH*(storyIndex: int): float32 =
  ## Two lines only for a headline that wraps; a longer title always needs a second line, a shorter one never.
  if wrapHeadlines and layoutTitleChars > 0 and storyIndex < view.len and view[storyIndex].title.runeLen > layoutTitleChars: rh * 2 else: rh
proc listRows*(): int = max(1, layoutListRows)

proc rowAt*(y: float32): int =
  ## The row offset from firstVisibleStoryIndex under y (in list coordinates, 0 = top of the first row).
  if not wrapHeadlines: return int(y / rh)
  var top = 0'f32
  while true:
    let rowHeight = storyH(firstVisibleStoryIndex + result)
    if y < top + rowHeight or firstVisibleStoryIndex + result >= view.len: return
    top += rowHeight
    inc result

proc ensureVisible*() =
  listFree = false
  let rows = listRows()
  let margin = min(2, rows div 4)
  if selectedStoryIndex < firstVisibleStoryIndex + margin: firstVisibleStoryIndex = max(0, selectedStoryIndex - margin)
  if not wrapHeadlines or layoutListHeight <= 0:
    if selectedStoryIndex > firstVisibleStoryIndex + rows - 1 - margin: firstVisibleStoryIndex = max(0, selectedStoryIndex - rows + 1 + margin)
    return
  # rows differ in height: move the top down until the selection (plus margin) fits
  let last = min(view.high, selectedStoryIndex + margin)
  if last - firstVisibleStoryIndex > rows * 2: firstVisibleStoryIndex = max(0, last - rows * 2)   # a long jump (G): skip most of the walk
  proc bottom(): float32 =
    for storyIndex in firstVisibleStoryIndex .. last: result += storyH(storyIndex)
  while firstVisibleStoryIndex < selectedStoryIndex and bottom() > layoutListHeight: inc firstVisibleStoryIndex

proc ensureNavVisible*() =
  navFree = false
  let rows = max(1, layoutNavRows)
  if selectedNavIndex < firstVisibleNavIndex: firstVisibleNavIndex = selectedNavIndex
  if selectedNavIndex >= firstVisibleNavIndex + rows: firstVisibleNavIndex = selectedNavIndex - rows + 1

proc sortUp*(): bool = (sortCol in {scAge, scSource, scTitle}) != sortRev   ## arrow up

proc sortView*() =
  if sortCol == scNone: return
  let column = sortCol
  let reverse = sortRev
  view.sort(proc (first, second: StoryRow): int =
    result = case column
      of scAge: cmp(second.published, first.published)   # first order: newest first
      of scSource: cmp(first.feedTitle.toLowerAscii, second.feedTitle.toLowerAscii)
      of scTitle: cmp(first.title.toLowerAscii, second.title.toLowerAscii)
      of scNone: 0
    if result == 0: result = cmp(second.published, first.published)
    if reverse: result = -result)

var hideOnLeave*: HashSet[int64]   ## headlines `R` marked read: listed until the headlines column is left

proc keepReadRows*(old: seq[StoryRow]) =
  ## Unread-only list of the same source again: the headlines read meanwhile stay in it (the query drops them), until
  ## another source, search or filter is chosen. Newest first, as the query sorts.
  var shown, feeds = initHashSet[int64]()
  for story in view: shown.incl story.id
  for feed in feedList: feeds.incl feed.id      # the stories of a feed deleted meanwhile are gone
  var added = false
  for story in old:
    if story.read and story.id notin shown and story.feedId in feeds:
      view.add story
      added = true
  if added: view.sort(proc (first, second: StoryRow): int = cmp((second.published, second.id), (first.published, first.id)))

proc markedStories*(): Slice[int] =
  ## The range `V` marked in STORIES (indexes into view); empty when nothing is marked.
  if storyMarkId != 0:
    for index, story in view:
      if story.id == storyMarkId:
        return min(index, selectedStoryIndex) .. max(index, selectedStoryIndex)
  1 .. 0

proc storiesOf(row: NavRow, searching: bool): seq[StoryRow] =
  ## The stories of the source, or those the search finds, without the :mute words.
  if searching: result = database.storiesByIds(database.searchStories(query, 300))
  elif row.kind == nkFeatured:
    let ids = featuredIds()
    if ids.len > 0: result = database.stories(unreadOnly = unreadOnly, feedIds = ids)
  else:
    result = database.stories(feedId = (if row.kind == nkFeed: row.id else: 0), unreadOnly = unreadOnly,
                              starredOnly = row.kind == nkStar, laterOnly = row.kind == nkLater, failedOnly = row.kind == nkErrors, folderId = (if row.kind == nkFolder: row.id else: 0))
  if muted.len > 0: result.keepItIf(it.starred or it.later > 0 or not isMuted(it.title, muted))

proc leftEmptyRow(row: NavRow): bool =
  ## Another source than the one shown is selected now, and that one has no unread stories: with hideEmpty its row goes.
  hideEmpty and sourceKey(row) != shownSource and
    nav.anyIt(it.kind in {nkFeed, nkFolder} and it.unread == 0 and sourceKey(it) == shownSource)

proc rowOf(stories: seq[StoryRow], id: int64): int =
  ## -1 if it is not listed.
  result = -1
  for index, story in stories:
    if story.id == id: result = index

proc rebuildView*(keep = currentId()) =
  ## The story list of the selected source (or the search), sorted; `keep` stays selected when it is still in it.
  var row = nav[selectedNavIndex]
  if leftEmptyRow(row):
    reloadCounts()   # the row left was kept only because it was selected (`R`): now it goes
    row = nav[selectedNavIndex]
    ensureNavVisible()
  shownSource = sourceKey(row)
  let searching = query.strip().len > 0
  let key = $row.kind & "|" & $row.id & "|" & query & "|" & $unreadOnly
  let old = if unreadOnly and not searching: view else: @[]   # only keepReadRows needs it; the copy is deep
  let sameView = key == viewKey
  if not sameView:
    hideOnLeave.clear()
    creditDwell()   # the new first headline was not chosen by the user: its time must not count, nor the old one's for the new feed
  view = storiesOf(row, searching)
  if storyMarkId != 0 and (not sameView or not view.anyIt(it.id == storyMarkId)): storyMarkId = 0
  if sameView and unreadOnly and not searching: keepReadRows(old)
  viewKey = key
  sortView()
  selectedStoryIndex = max(0, view.rowOf(keep))
  if listFree and sameView: firstVisibleStoryIndex = clamp(firstVisibleStoryIndex, 0, max(0, view.high))   # a refresh does not undo wheel scrolling
  else: ensureVisible()

proc sortName*(column: SortCol): string =
  case column
  of scAge: tr("age")
  of scSource: tr("source")
  of scTitle: tr("headline")
  of scNone: tr("time")

proc sortBy*(column: SortCol) =
  ## A column title was clicked / its key pressed; the same column again reverses the order.
  if column == scNone: return
  if sortCol == column: sortRev = not sortRev
  else:
    sortCol = column
    sortRev = false
  rebuildView()
  savePrefs()
  statusMessage = tr("sort: $1", [sortName(column) & " " & (if column == scAge: (if sortUp(): tr("newest first") else: tr("oldest first"))
                                                            else: (if sortUp(): "A-Z" else: "Z-A"))])

proc showSource*(): bool =
  ## The SOURCE column tells the stories of several feeds apart; the stories of one feed all have the same source.
  nav[selectedNavIndex].kind != nkFeed or query.strip().len > 0

proc titleCol*(): int = (if showSource(): 20 else: 8)   ## first character column of the headlines

proc headerCol*(px: float32): SortCol =
  ## Column under x (pixels from the left of STORIES); mirrors drawStories.
  let pixelColumn = px / cw
  if pixelColumn < 3: scNone elif pixelColumn < 8: scAge elif showSource() and pixelColumn < 20: scSource else: scTitle

proc shiftFolders(feedFolder: int64, delta: int, crossesZero: var bool): seq[int64] =
  ## Adds `delta` to the unread count of the folder and those above it; returns them.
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

proc shiftUnread(feedId: int64, delta: int) =
  ## One story of the feed was marked read / unread: the counts follow without reloading every feed (reloadCounts takes
  ## ~30 ms with 5000 feeds). Feed, the folders above it and ALL, in feedList / folderList and in the nav rows.
  var folderId = 0'i64
  var crossesZero = false   # with hideEmpty a row appears / vanishes there: the full reload decides which
  for feed in feedList.mitems:
    if feed.id == feedId:
      feed.unread += delta
      crossesZero = crossesZero or feed.unread <= 0 or feed.unread == delta
      folderId = feed.folderId
  let chain = shiftFolders(folderId, delta, crossesZero)
  for row in nav.mitems:
    if row.kind == nkAll or (row.kind == nkFeed and row.id == feedId) or (row.kind == nkFolder and row.id in chain) or
       (row.kind == nkFeatured and featured(feedId)): row.unread += delta
  if crossesZero and hideEmpty: reloadCounts()

proc setLater*(storyIndex: int, at: int64, label: string) =
  ## Puts the story on / takes it off the read-later list; undoable, the count follows.
  let was = view[storyIndex].later
  pushUndo(UndoEntry(kind: ukLater, id: view[storyIndex].id, stamp: was, label: label))
  database.setLater(view[storyIndex].id, at)
  view[storyIndex].later = at
  later += ord(at > 0) - ord(was > 0)
  for row in nav.mitems:
    if row.kind == nkLater: row.unread = later

proc doneLater*(storyIndex: int) =
  ## The story was read: off the read-later list. Its row stays in the view until the view is built again.
  if storyIndex in 0 ..< view.len and view[storyIndex].later > 0: setLater(storyIndex, 0, tr("read, off later: $1", [view[storyIndex].title]))

proc markRead*(storyIndex: int, isRead: bool, reading = true) =
  ## `reading` = false: passed over (scrolled off), not read; it stays on the read-later list.
  if reading and isRead and selectedNavIndex < nav.len and nav[selectedNavIndex].kind == nkLater: doneLater(storyIndex)
  if storyIndex notin 0 ..< view.len or view[storyIndex].read == isRead: return
  database.setRead(view[storyIndex].id, isRead)
  view[storyIndex].read = isRead
  shiftUnread(view[storyIndex].feedId, if isRead: -1 else: 1)

proc dropHidden*() =
  ## The headlines `R` marked read leave the list.
  if hideOnLeave.len > 0:
    view.keepItIf(it.id notin hideOnLeave)
    hideOnLeave.clear()
    rebuildView()

proc setFocus*(pane: Pane) =
  ## Leaving the headlines column: the selected headline counts as read now, the headlines `R` marked read go.
  if pane != pStories: storyMarkId = 0
  if focus == pStories and pane != pStories:
    creditDwell()
    markRead(selectedStoryIndex, true)
    dropHidden()
  focus = pane

proc markedCountText(count: int, isRead: bool): string =
  if isRead: tr("marked $1 read", [$count]) else: tr("marked $1 unread", [$count])

proc setReadRange(range: Slice[int], isRead: bool): tuple[changed, laters: int] =
  ## Marks the headlines of `range` read / unread in one undo step. In READ LATER read also takes them off the list.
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
  ## In READ LATER this also empties the list (read = done), in one undo step.
  let done = setReadRange(0 .. view.high, true)
  statusMessage = if done.laters > 0: tr("marked $1 read, $2 off read later", [$view.len, $done.laters]) else: markedCountText(view.len, true)

proc toggleReadRange*(range: Slice[int]) =
  ## Any unread one: all read; else all unread.
  var isRead = false
  for index in range:
    if not view[index].read: isRead = true
  let done = setReadRange(range, isRead)
  statusMessage = markedCountText(done.changed, isRead)

proc toggleStarRange*(range: Slice[int]) =
  ## Any without a star: all get one; else all lose it. One undo step.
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

proc markOlderRead(row: NavRow, olderThan: int64): seq[int64] =
  ## Marks what is older in the feed or folder `row` (else in all feeds) read; returns the stories that were unread.
  let feedId = if row.kind == nkFeed: row.id else: 0
  let folderId = if row.kind == nkFolder: row.id else: 0
  result = database.unreadIds(feedId, olderThan, folderId)
  database.markAllRead(feedId, olderThan, folderId)

proc showRead(cutoff: int64) =
  ## The listed stories older than `cutoff` stay listed (as read) until the headlines column is left.
  for story in view.mitems:
    if story.read or story.published >= cutoff: continue
    story.read = true
    if unreadOnly: hideOnLeave.incl story.id

proc markFeedRead*(days = 0) =
  ## The selected feed and every headline in it (also those beyond the list limit). With days > 0 (`7R`): only what is
  ## older than that, in the selected feed, folder or ALL.
  let row = nav[selectedNavIndex]
  var changed: seq[int64]
  if days > 0:
    if row.kind notin {nkAll, nkFolder, nkFeed}:
      statusMessage = tr("select a feed or folder")
      return
    changed = markOlderRead(row, nowUnix() - int64(days) * 86400)
    statusMessage = trn("marked read: older than $1 day", "marked read: older than $1 days", days, days)
  elif row.kind != nkFeed:
    statusMessage = tr("select a feed")
    return
  else:
    changed = database.unreadIds(row.id)
    database.markAllRead(row.id)
    statusMessage = tr("feed marked read")
  if changed.len > 0:
    let label = if days > 0: tr("marked $1 read (older than $2 d)", [$changed.len, $days])
                else: tr("marked $1 read in $2", [$changed.len, row.label])
    pushUndo(UndoEntry(kind: ukRead, ids: changed, label: label))
  showRead(if days > 0: nowUnix() - int64(days) * 86400 else: high(int64))
  reloadCounts()
  rebuildView()

proc setLanguage*(name: string) =
  ## Switches the program's language at runtime (texts, SOURCES categories, repaint).
  languageName = name
  applyLanguage(name)
  readKey = ""                       # the READ lines carry their labels
  reloadCounts()
  invalidate()
