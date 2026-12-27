## What the keys do to the selected headline, folder or view: open, copy, read, star, later, fold, sort, font size.
##
## Input:  the selection or `V` range of the shared state, a typed count (0 = none).
## Output: the new state in the database, the shared state and settings.json, with undo entries; the browser or clipboard; a
##         status message.
import std/sets
import queries/queries
import win
import ../cmdline/cmdline, ../state/state, ../model/model, ../readtext/readtext, ../undo/undo
import gettext_i18n

useDomain "feedmatrix"

proc copyMarked*(): bool =
  ## Copies the text marked in READ (mouse or `V`) and ends `V`; false when nothing is marked.
  let marked = markedText()
  if marked.len == 0: return false
  toClipboard(marked)
  statusMessage = tr("text copied")
  if lineMark:
    lineMark = false
    markTo = markFrom
  true

proc openSel*() =
  storyMarkId = 0
  if selectedStoryIndex < view.len:
    jumps.note(shownSource)
    openUrl(database.storyBody(view[selectedStoryIndex].id).url)
    doneLater(selectedStoryIndex)   # opened in the browser = read, in any view
    markRead(selectedStoryIndex, true)

proc foldIdOf(row: NavRow): int64 =
  ## The `collapsed` entry of the group the row heads or is listed in, 0 = none.
  if row.kind == nkErrors or row.inErrors: ErrorsFoldId
  elif row.kind == nkFeatured or row.inFeatured: FeaturedFoldId
  elif row.kind in {nkSearches, nkSearch}: SearchFoldId
  elif row.kind == nkFolder: row.id
  elif row.kind == nkFeed: row.folderId
  else: 0

proc toggleAllFolds() =
  if collapsed.len > 0: collapsed.clear()
  else:
    for folder in folderList: collapsed.incl folder.id
    collapsed.incl ErrorsFoldId
    collapsed.incl FeaturedFoldId
    collapsed.incl SearchFoldId

proc toggleFold*(all = false) =
  ## `z`: close / open the folder of the selected SOURCES row (a feed selects its folder first, so the selection stays
  ## visible); `Z`: close every folder, or open all when some are closed.
  if all: toggleAllFolds()
  else:
    let id = foldIdOf(nav[selectedNavIndex])
    if id == 0: return
    if id in collapsed: collapsed.excl id else: collapsed.incl id
    for rowIndex, navRow in nav:
      if navRow.kind in {nkFolder, nkErrors, nkFeatured, nkSearches} and foldIdOf(navRow) == id: selectedNavIndex = rowIndex
  reloadCounts()
  ensureNavVisible()
  rebuildView(0)
  firstVisibleStoryIndex = 0
  savePrefs()

proc fontStep*(delta: int) =
  fontPt = clamp(fontPt + delta, 8, 40)
  applyFont()
  savePrefs()

proc actionRange(count: int): Slice[int] =
  ## What r / s / x act on: the `V` range, else `count` headlines from the selected one; empty: the selected one alone.
  if storyMarkId != 0:
    result = markedStories()
    storyMarkId = 0
  elif count > 1 and selectedStoryIndex < view.len:
    result = selectedStoryIndex .. min(view.high, selectedStoryIndex + count - 1)
  else: result = 1 .. 0

proc toggleRead*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleReadRange(range)
  elif selectedStoryIndex < view.len:
    let story = view[selectedStoryIndex]
    markRead(selectedStoryIndex, not story.read)
    pushUndo(UndoEntry(kind: ukRead, ids: @[story.id], flag: story.read, label: (if story.read: tr("marked unread: $1", [story.title]) else: tr("marked read: $1", [story.title]))))

proc toggleStar*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleStarRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    pushUndo(UndoEntry(kind: ukStar, id: view[selectedStoryIndex].id, label: (if view[selectedStoryIndex].starred: tr("unstarred: $1", [title]) else: tr("starred: $1", [title]))))
    database.toggleStar(view[selectedStoryIndex].id)
    view[selectedStoryIndex].starred = not view[selectedStoryIndex].starred
    reloadCounts()

proc toggleLater*(count = 0) =
  let range = actionRange(count)
  if range.len > 0: toggleLaterRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    if view[selectedStoryIndex].later > 0: setLater(selectedStoryIndex, 0, tr("off later: $1", [title]))
    else: setLater(selectedStoryIndex, nowUnix(), tr("read later: $1", [title]))

proc toggleMarkedView(kind: NavKind) =
  ## S / X: to the STARRED / READ LATER row, again: back to ALL.
  selectedNavIndex = (if nav[selectedNavIndex].kind == kind: 0 else: 1 + ord(kind) - ord(nkStar))
  ensureNavVisible()
  query = ""
  rebuildView(0)

proc toggleStarredView*() = toggleMarkedView(nkStar)

proc toggleLaterView*() = toggleMarkedView(nkLater)

proc sortByTime*() =
  sortCol = scNone
  sortRev = false
  rebuildView()
  savePrefs()
  statusMessage = tr("sort: $1", [sortName(scNone)])

proc cycleSort*() =
  ## `t`: the next order, time -> age -> source -> headline -> time.
  if sortCol == SortCol.high: sortByTime()
  else: sortBy(succ(sortCol))

proc copyLink*() =
  if selectedStoryIndex < view.len:
    toClipboard(database.storyBody(view[selectedStoryIndex].id).url)
    statusMessage = tr("link copied")
