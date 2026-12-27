## The SOURCES tree: its rows, unread counts, the ★ FEATURED and ⚠ ERRORS groups, feed ranks, the 48 h volume.
##
## Input:  feeds, folders and counts from the database; the settings and the selected row from the shared state.
## Output: nav, feedList, folderList, the counts and heatMap in the shared state, the selected row kept; sourceKey /
##         parseSourceKey: a row as text for settings.json and back.
import std/[strutils, tables, sets, algorithm, sequtils]
import store/store, queries/queries, grid
from win import invalidate
from ../cmdline/cmdline import categoryNames
import ../state/state, ../prefs/language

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
  of nkSearches: "searches"
  of nkSearch: "search:" & $row.id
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
  if key == "searches": return (nkSearches, 0'i64)
  if parts.len != 2 or parts[0] notin ["folder", "feed", "search"]: return
  let kind = if parts[0] == "folder": nkFolder elif parts[0] == "feed": nkFeed else: nkSearch
  try: result = (kind, int64(parseBiggestInt(parts[1])))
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

proc addSearchRows(label: string) =
  ## / SEARCH: the saved searches, a foldable group; not listed without any.
  if savedSearches.len == 0: return
  let folded = SearchFoldId in collapsed
  nav.add NavRow(kind: nkSearches, label: label, unread: searchCounts.getOrDefault(0), folded: folded)
  if folded: return
  for search in savedSearches:
    nav.add NavRow(kind: nkSearch, id: search.id, depth: 1, label: search.name, unread: searchCounts.getOrDefault(search.id))

proc searchMatch*(row: NavRow): string =
  ## The full-text expression of a saved search, of / SEARCH: any of them; "" for other rows.
  if row.kind notin {nkSearches, nkSearch}: return
  var matches: seq[string]
  for search in savedSearches:
    if row.kind == nkSearches or search.id == row.id: matches.add "(" & matchText(search.words) & ")"
  result = if matches.len > 0: matches.join(" OR ") else: "\"\""   # finds nothing; "" would mean every story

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
  addSearchRows("/ " & names[ord(nkSearches)])
  addFeaturedRows("★ " & names[ord(nkFeatured)], keep, keepGroup)
  addErrorRows("⚠ " & names[ord(nkErrors)], keep)
  addTreeRows(if keepGroup == 0: keep else: (nkAll, 0'i64))   # selected in FEATURED / ERRORS: the tree copy needs no exemption
  selectRow(keep, keepGroup)
  searchesStale = true   # new stories, others read: the saved searches are run again

proc recomputeHeat*() =
  heatMap = database.heat(nowUnix())
  for hour in 0 ..< grid.Hours: storiesPerHour[hour] = 0
  for counts in heatMap.counts.values:
    for hour in 0 ..< grid.Hours: storiesPerHour[hour] += counts[hour]

proc setLanguage*(name: string) =
  ## Switches the program's language at runtime (texts, SOURCES categories, repaint).
  languageName = name
  applyLanguage(name)
  readKey = ""                       # the READ lines carry their labels
  reloadCounts()
  invalidate()
