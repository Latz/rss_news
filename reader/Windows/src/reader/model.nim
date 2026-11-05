## The SOURCES tree and the STORIES list: counts, sorting, selection, read state.
import std/[strutils, tables, sets, algorithm, sequtils, times]
from std/unicode import runeLen
import store, queries, grid
import ../../../../SignalGrid/Windows/src/gfx
import state

proc currentId*(): int64 = (if selPos < view.len: view[selPos].id else: 0)

proc starredCount*(): int =
  let st = db.prepare("SELECT count(*) FROM story WHERE starred = 1")
  defer: finalize(st)
  if st.step(): result = int(st.colInt(0))

proc addTreeRows*(keep: (NavKind, int64)) =
  ## Appends the folders (open unless in `collapsed`) with their feeds below to `nav`, walked with a stack (reader2's buildTree).
  ## With hideEmpty, rows without unread are left out, except `keep`, the selected one.
  var subfolders = initTable[int64, seq[int]]()
  for i, f in folderList: subfolders.mgetOrPut(f.parent, @[]).add i
  var feedsIn = initTable[int64, seq[int]]()
  for i, f in feedList: feedsIn.mgetOrPut(f.folderId, @[]).add i
  if rankFeeds:   # used most first; feedList is alphabetical, so equal ranks keep that order
    for list in feedsIn.mvalues:
      list.sort(proc (a, b: int): int =
        result = cmp(rankSnap.getOrDefault(feedList[b].id), rankSnap.getOrDefault(feedList[a].id))
        if result == 0: result = cmp(a, b))
  var stack: seq[tuple[folder: bool, index, depth: int]]
  proc pushLevel(parent: int64, depth: int) =
    for i in countdown(feedsIn.getOrDefault(parent).high, 0): stack.add (false, feedsIn[parent][i], depth)
    for i in countdown(subfolders.getOrDefault(parent).high, 0): stack.add (true, subfolders[parent][i], depth)
  pushLevel(0, 0)
  var seen = initHashSet[int64]()   # a damaged parent loop cannot repeat folders forever
  while stack.len > 0:
    let todo = stack.pop()
    if todo.folder:
      let f = folderList[todo.index]
      if f.id in seen: continue
      seen.incl f.id
      # unread-only view: a folder's count covers everything below, so 0 means no feed with unread; the selected row stays
      if hideEmpty and f.unread == 0 and keep != (nkFolder, f.id): continue
      nav.add NavRow(kind: nkFolder, id: f.id, folderId: f.id, depth: todo.depth, label: f.name, unread: f.unread,
                     folded: f.id in collapsed)
      if f.id notin collapsed: pushLevel(f.id, todo.depth + 1)
    else:
      let f = feedList[todo.index]
      if hideEmpty and f.unread == 0 and keep != (nkFeed, f.id): continue
      nav.add NavRow(kind: nkFeed, id: f.id, folderId: f.folderId, depth: todo.depth, label: f.title, url: f.url,
                     unread: f.unread, failed: f.error.len > 0)

proc sourceKey*(row: NavRow): string =
  ## The row as stored in settings.json (lastSource).
  case row.kind
  of nkAll: "all"
  of nkStar: "starred"
  of nkFolder: "folder:" & $row.id
  of nkFeed: "feed:" & $row.id

proc parseSourceKey*(key: string): (NavKind, int64) =
  ## Unknown or broken keys give ALL.
  result = (nkAll, 0'i64)
  let parts = key.split(':')
  if key == "starred": return (nkStar, 0'i64)
  if parts.len != 2 or parts[0] notin ["folder", "feed"]: return
  try: result = ((if parts[0] == "folder": nkFolder else: nkFeed), int64(parseBiggestInt(parts[1])))
  except ValueError: discard

proc snapRanks*() =
  ## The order of the feeds follows the ranks as of now; it stays until the next call (start, option switched).
  rankSnap.clear()
  for f in feedList: rankSnap[f.id] = f.rank

proc creditDwell*() =
  ## The headline that was selected for DwellSecs (keyboard reading) counts as one use of its feed; mouse picks were credited by the click.
  if selSince > 0 and not selMouse and selPos < view.len and epochTime() - selSince >= DwellSecs:
    db.bumpRank(view[selPos].feedId, nowUnix())
  selSince = 0

proc reloadCounts*() =
  ## Feeds, folders and their unread counts; the selected SOURCES row stays selected while it exists.
  ## The first call (nav still empty) selects the row of the last exit.
  let keep = if navSel < nav.len: (nav[navSel].kind, nav[navSel].id) else: parseSourceKey(lastSource)
  feedList = db.feedInfos(nowUnix())
  if rankFeeds and rankSnap.len == 0: snapRanks()
  folderList = db.folderInfos(feedList)
  starred = starredCount()
  var total = 0
  for f in feedList: total += f.unread
  nav = @[NavRow(kind: nkAll, label: "ALL", unread: total), NavRow(kind: nkStar, label: "★ STARRED", unread: starred)]
  addTreeRows(keep)
  navSel = 0
  for i, row in nav:
    if row.kind == keep[0] and row.id == keep[1]: navSel = i

proc recomputeHeat*() =
  heatMap = db.heat(nowUnix())
  for i in 0 ..< grid.Hours: gspark[i] = 0
  for counts in heatMap.counts.values:
    for i in 0 ..< grid.Hours: gspark[i] += counts[i]

proc storyH*(p: int): float32 =
  ## Two lines only for a headline that wraps; a longer title always needs a second line, a shorter one never.
  if wrapHeadlines and lyTitleRoom > 0 and p < view.len and view[p].title.runeLen > lyTitleRoom: rh * 2 else: rh
proc listRows*(): int = max(1, lyListRows)

proc rowAt*(y: float32): int =
  ## The row offset from topPos under y (in list coordinates, 0 = top of the first row).
  if not wrapHeadlines: return int(y / rh)
  var top = 0'f32
  while true:
    let h = storyH(topPos + result)
    if y < top + h or topPos + result >= view.len: return
    top += h
    inc result

proc ensureVisible*() =
  listFree = false
  let rows = listRows()
  let margin = min(2, rows div 4)
  if selPos < topPos + margin: topPos = max(0, selPos - margin)
  if not wrapHeadlines or lyListH <= 0:
    if selPos > topPos + rows - 1 - margin: topPos = max(0, selPos - rows + 1 + margin)
    return
  # rows differ in height: move the top down until the selection (plus margin) fits
  let last = min(view.high, selPos + margin)
  if last - topPos > rows * 2: topPos = max(0, last - rows * 2)   # a long jump (G): skip most of the walk
  proc bottom(): float32 =
    for p in topPos .. last: result += storyH(p)
  while topPos < selPos and bottom() > lyListH: inc topPos

proc ensureNavVisible*() =
  navFree = false
  let rows = max(1, lyNavRows)
  if navSel < navTop: navTop = navSel
  if navSel >= navTop + rows: navTop = navSel - rows + 1

proc sortUp*(): bool = (sortCol in {scAge, scSource, scTitle}) != sortRev   ## arrow up

proc sortView*() =
  if sortCol == scNone: return
  let column = sortCol
  let reverse = sortRev
  view.sort(proc (a, b: StoryRow): int =
    result = case column
      of scAge: cmp(b.published, a.published)   # first order: newest first
      of scSource: cmp(a.feedTitle.toLowerAscii, b.feedTitle.toLowerAscii)
      of scTitle: cmp(a.title.toLowerAscii, b.title.toLowerAscii)
      of scNone: 0
    if result == 0: result = cmp(b.published, a.published)
    if reverse: result = -result)

var hideOnLeave*: HashSet[int64]   ## headlines `r` marked read: listed until the headlines column is left

proc keepReadRows*(old: seq[StoryRow]) =
  ## Unread-only list of the same source again: the headlines read meanwhile stay in it (the query drops them), until
  ## another source, search or filter is chosen. Newest first, as the query sorts.
  var shown, feeds = initHashSet[int64]()
  for s in view: shown.incl s.id
  for f in feedList: feeds.incl f.id      # the stories of a feed deleted meanwhile are gone
  var added = false
  for s in old:
    if s.read and s.id notin shown and s.feedId in feeds:
      view.add s
      added = true
  if added: view.sort(proc (a, b: StoryRow): int = cmp((b.published, b.id), (a.published, a.id)))

proc rebuildView*(keep = currentId()) =
  ## The story list of the selected source (or the search), sorted; `keep` stays selected when it is still in it.
  let row = nav[navSel]
  let searching = query.strip().len > 0
  let key = $row.kind & "|" & $row.id & "|" & query & "|" & $unreadOnly
  let old = view
  view = if searching: db.storiesByIds(db.searchStories(query, 300))
         else: db.stories(feedId = (if row.kind == nkFeed: row.id else: 0), unreadOnly = unreadOnly,
                          starredOnly = row.kind == nkStar, folderId = (if row.kind == nkFolder: row.id else: 0))
  let sameView = key == viewKey
  if not sameView: hideOnLeave.clear()
  if sameView and unreadOnly and not searching: keepReadRows(old)
  viewKey = key
  sortView()
  selPos = 0
  for i, s in view:
    if s.id == keep: selPos = i
  if listFree and sameView: topPos = clamp(topPos, 0, max(0, view.high))   # a refresh does not undo wheel scrolling
  else: ensureVisible()

proc sortName*(c: SortCol): string =
  case c
  of scAge: "age"
  of scSource: "source"
  of scTitle: "headline"
  of scNone: "time"

proc sortBy*(c: SortCol) =
  ## A column title was clicked / its key pressed; the same column again reverses the order.
  if c == scNone: return
  if sortCol == c: sortRev = not sortRev
  else:
    sortCol = c
    sortRev = false
  rebuildView()
  savePrefs()
  msg = "sort: " & sortName(c) & " " & (if c == scAge: (if sortUp(): "newest first" else: "oldest first")
                                        else: (if sortUp(): "A-Z" else: "Z-A"))

proc showSource*(): bool =
  ## The SOURCE column tells the stories of several feeds apart; the stories of one feed all have the same source.
  nav[navSel].kind != nkFeed or query.strip().len > 0

proc titleCol*(): int = (if showSource(): 21 else: 9)   ## first character column of the headlines

proc headerCol*(px: float32): SortCol =
  ## Column under x (pixels from the left of STORIES); mirrors drawStories.
  let c = px / cw
  if c < 3: scNone elif c < 9: scAge elif showSource() and c < 21: scSource else: scTitle

proc markRead*(i: int, v: bool) =
  if i notin 0 ..< view.len or view[i].read == v: return
  db.setRead(view[i].id, v)
  view[i].read = v
  reloadCounts()

proc setFocus*(p: Pane) =
  ## Leaving the headlines column: the selected headline counts as read now, the headlines `r` marked read go.
  if focus == pStories and p != pStories:
    creditDwell()
    markRead(selPos, true)
    if hideOnLeave.len > 0:
      view.keepItIf(it.id notin hideOnLeave)
      hideOnLeave.clear()
      rebuildView()
  focus = p

proc markViewRead*() =
  db.exec("BEGIN")
  for s in view.mitems:
    if not s.read:
      db.setRead(s.id, true)
      s.read = true
  db.exec("COMMIT")
  reloadCounts()
  msg = "marked " & $view.len & " read"

proc markFeedRead*(days = 0) =
  ## The selected feed and every headline in it (also those beyond the list limit). With days > 0 (`7r`): only what is
  ## older than that, in the selected feed, folder or ALL.
  let row = nav[navSel]
  if days > 0:
    if row.kind notin {nkAll, nkFolder, nkFeed}:
      msg = "select a feed or folder"
      return
    db.markAllRead(feedId = (if row.kind == nkFeed: row.id else: 0), olderThan = nowUnix() - int64(days) * 86400,
                   folderId = (if row.kind == nkFolder: row.id else: 0))
    msg = "marked read: older than " & $days & " day(s)"
  elif row.kind != nkFeed:
    msg = "select a feed"
    return
  else:
    db.markAllRead(row.id)
    msg = "feed marked read"
  let cutoff = if days > 0: nowUnix() - int64(days) * 86400 else: high(int64)
  for s in view.mitems:   # they stay listed (as read) until the headlines column is left
    if not s.read and s.published < cutoff:
      s.read = true
      if unreadOnly: hideOnLeave.incl s.id
  reloadCounts()
  rebuildView()
