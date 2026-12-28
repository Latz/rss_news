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
  ## How many stories fulfil a condition.
  ## `condition` must be word for word the one of a partial index (story_starred, story_later): else the whole table is read.
  ## Input:  condition: SQL, as below
  ## Output: the number
  let statement = database.prepare("SELECT count(*) FROM story WHERE " & condition)
  defer: finalize(statement)
  if statement.step(): result = int(statement.colInt(0))

proc starredCount*(): int =
  ## How many stories have a star.
  ## Input:  none (the store)
  ## Output: the number
  markedCount("starred = 1")

proc feedRow(feed: FeedInfo, depth: int): NavRow =
  ## The row of SOURCES for a feed.
  ## Input:  feed: the feed; depth: how deep it is indented
  ## Output: the row
  NavRow(kind: nkFeed, id: feed.id, folderId: feed.folderId, depth: depth, label: feed.title, url: feed.url,
         unread: feed.unread, failed: feed.error.len > 0)

proc feedsByFolder(): Table[int64, seq[int]] =
  ## Indexes into feedList for each folder id.
  ## Input:  none (feedList, rankSnap)
  ## Output: the indexes in the order to list them, folder id 0 = no folder
  for index, feed in feedList: result.mgetOrPut(feed.folderId, @[]).add index
  if rankFeeds:   # used most first; feedList is alphabetical, so equal ranks keep that order
    for list in result.mvalues:
      list.sort(proc (first, second: int): int =
        result = cmp(rankSnap.getOrDefault(feedList[second].id), rankSnap.getOrDefault(feedList[first].id))
        if result == 0: result = cmp(first, second))

proc addFolderRow(folder: FolderInfo, depth: int, keep: (NavKind, int64), seen: var HashSet[int64]): bool =
  ## Appends the folder's row unless it is hidden; true when what is in it follows below.
  ## Input:  folder: the folder; depth: how deep it is indented; keep: the selected row, never hidden; seen: ids listed so far
  ## Output: true / false as above; the row in nav, the id in `seen`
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
  ## Input:  keep: kind and id of the selected row
  ## Output: the rows appended to nav
  var subfolders = initTable[int64, seq[int]]()
  for index, folder in folderList: subfolders.mgetOrPut(folder.parent, @[]).add index
  let feedsIn = feedsByFolder()
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    ## Puts what a folder holds on the stack.
    ## Input:  parent: the folder's id, 0 = the top level; depth: how deep it is indented
    ## Output: `stack`
    # the stack pops what was pushed last first: inside a folder its subfolders come before its feeds, but the feeds
    # without a folder (parent 0) are listed above all folders
    proc pushFeeds() =
      ## The feeds of the folder.
      ## Input:  none (parent, depth)
      ## Output: `stack`
      for childIndex in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][childIndex], depth)
    proc pushFolders() =
      ## The subfolders of the folder.
      ## Input:  none (parent, depth)
      ## Output: `stack`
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
  ## Input:  row: a row of SOURCES
  ## Output: the key, see parseSourceKey
  case row.kind
  of nkAll: "all"
  of nkStar: "starred"
  of nkLater: "later"
  of nkFeatured: "featured"
  of nkErrors: "errors"
  of nkSearches: "searches"
  of nkAlerts: "alerts"
  of nkSearch: "search:" & $row.id
  of nkFolder: "folder:" & $row.id
  of nkFeed: "feed:" & $row.id

proc parseSourceKey*(key: string): (NavKind, int64) =
  ## The kind and id a stored key stands for.
  ## Unknown or broken keys give ALL.
  ## Input:  key: what sourceKey made
  ## Output: kind and id, id 0 for the rows that have none
  result = (nkAll, 0'i64)
  let parts = key.split(':')
  if key == "starred": return (nkStar, 0'i64)
  if key == "later": return (nkLater, 0'i64)
  if key == "errors": return (nkErrors, 0'i64)
  if key == "featured": return (nkFeatured, 0'i64)
  if key == "searches": return (nkSearches, 0'i64)
  if key == "alerts": return (nkAlerts, 0'i64)
  if parts.len != 2 or parts[0] notin ["folder", "feed", "search"]: return
  let kind = if parts[0] == "folder": nkFolder elif parts[0] == "feed": nkFeed else: nkSearch
  try: result = (kind, int64(parseBiggestInt(parts[1])))
  except ValueError: discard

proc snapRanks*() =
  ## The order of the feeds follows the ranks as of now; it stays until the next call (start, option switched).
  ## Input:  none (feedList)
  ## Output: rankSnap, featuredSnap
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
  ## Input:  feedId: the feed's id
  ## Output: true: it is listed there
  rankFeeds and feedId in featuredSnap

proc featuredIds*(): seq[int64] =
  ## The feeds under FEATURED.
  ## Input:  none (featuredSnap)
  ## Output: their ids, in the order of feedList
  for feed in feedList:
    if featured(feed.id): result.add feed.id

proc groupOf(row: NavRow): int =
  ## The group a row is listed in.
  ## Input:  row: a row of SOURCES
  ## Output: 1 = ERRORS, 2 = FEATURED, 0 = the tree
  (if row.inErrors: 1 elif row.inFeatured: 2 else: 0)   # a feed can be listed in three places

proc addFeaturedRows(label: string, keep: (NavKind, int64), keepGroup: int) =
  ## ★ FEATURED: the feeds rankFeeds rated up (used most), most used first, foldable like ⚠ ERRORS.
  ## Input:  label: the group's name; keep: kind and id of the selected row; keepGroup: its group
  ## Output: the rows appended to nav, none without such feeds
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
  ## Input:  label: the group's name
  ## Output: the rows appended to nav
  if savedSearches.len == 0: return
  let folded = SearchFoldId in collapsed
  nav.add NavRow(kind: nkSearches, label: label, unread: searchCounts.getOrDefault(0), folded: folded)
  if folded: return
  for search in savedSearches:
    nav.add NavRow(kind: nkSearch, id: search.id, depth: 1, label: search.name, unread: searchCounts.getOrDefault(search.id))

proc searchMatch*(row: NavRow): string =
  ## The full-text expression of a saved search, of / SEARCH: any of them; "" for other rows.
  ## Input:  row: a row of SOURCES
  ## Output: the FTS5 expression, "" for other rows
  if row.kind notin {nkSearches, nkSearch}: return
  var matches: seq[string]
  for search in savedSearches:
    if row.kind == nkSearches or search.id == row.id: matches.add "(" & matchText(search.words) & ")"
  result = if matches.len > 0: matches.join(" OR ") else: "\"\""   # finds nothing; "" would mean every story

proc addErrorRows(label: string, keep: (NavKind, int64)) =
  ## ⚠ ERRORS: the feeds whose last fetch failed, as a foldable group (only while there are some, or it is selected).
  ## Input:  label: the group's name; keep: kind and id of the selected row
  ## Output: the rows appended to nav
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
  ## Selects a row again after nav was rebuilt.
  ## A feed listed more than once: the row of the same group wins, else the first.
  ## Input:  keep: its kind and id; keepGroup: its group
  ## Output: selectedNavIndex, 0 (ALL) when it is gone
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
  ## Input:  none (store, settings, the selected row)
  ## Output: feedList, folderList, nav, the counts and selectedNavIndex; searchesStale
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
  let alertCount = database.unreadAlerts().len
  if alertCount > 0 or shownSource == "alerts":   # there while it has unread stories, or is the source shown
    nav.add NavRow(kind: nkAlerts, label: "! " & names[ord(nkAlerts)], unread: alertCount)
  addSearchRows("/ " & names[ord(nkSearches)])
  addFeaturedRows("★ " & names[ord(nkFeatured)], keep, keepGroup)
  addErrorRows("⚠ " & names[ord(nkErrors)], keep)
  addTreeRows(if keepGroup == 0: keep else: (nkAll, 0'i64))   # selected in FEATURED / ERRORS: the tree copy needs no exemption
  selectRow(keep, keepGroup)
  searchesStale = true   # new stories, others read: the saved searches are run again

proc recomputeHeat*() =
  ## Counts the stories per hour of the last 48 hours, per feed and in all.
  ## Input:  none (the store)
  ## Output: heatMap, storiesPerHour
  heatMap = database.heat(nowUnix())
  for hour in 0 ..< grid.Hours: storiesPerHour[hour] = 0
  for counts in heatMap.counts.values:
    for hour in 0 ..< grid.Hours: storiesPerHour[hour] += counts[hour]

proc setLanguage*(name: string) =
  ## Switches the program's language at runtime (texts, SOURCES categories, repaint).
  ## Input:  name: "auto" or a language with a file
  ## Output: languageName, the texts, a repaint request
  languageName = name
  applyLanguage(name)
  readKey = ""                       # the READ lines carry their labels
  reloadCounts()
  invalidate()
