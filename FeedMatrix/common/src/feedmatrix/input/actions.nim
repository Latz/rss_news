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
  ## Input:  none (the mark in READ)
  ## Output: true: the text is in the clipboard, statusMessage set
  let marked = markedText()
  if marked.len == 0: return false
  toClipboard(marked)
  statusMessage = tr("text copied")
  if lineMark:
    lineMark = false
    markTo = markFrom
  true

proc openSel*() =
  ## Opens the selected story in the browser and marks it read.
  ## Input:  none (selectedStoryIndex)
  ## Output: the browser opened, the read and read-later state changed
  storyMarkId = 0
  if selectedStoryIndex < view.len:
    jumps.note(shownSource)
    openUrl(database.storyBody(view[selectedStoryIndex].id).url)
    doneLater(selectedStoryIndex)   # opened in the browser = read, in any view
    markRead(selectedStoryIndex, true)

proc foldIdOf(row: NavRow): int64 =
  ## The `collapsed` entry of the group the row heads or is listed in, 0 = none.
  ## Input:  row: a row of SOURCES
  ## Output: the folder's id or one of the ...FoldId constants, 0 = none
  if row.kind == nkErrors or row.inErrors: ErrorsFoldId
  elif row.kind == nkFeatured or row.inFeatured: FeaturedFoldId
  elif row.kind in {nkSearches, nkSearch}: SearchFoldId
  elif row.kind == nkFolder: row.id
  elif row.kind == nkFeed: row.folderId
  else: 0

proc toggleAllFolds() =
  ## `Z`: opens all folders and groups when some are closed, else closes all.
  ## Input:  none (collapsed)
  ## Output: collapsed
  if collapsed.len > 0: collapsed.clear()
  else:
    for folder in folderList: collapsed.incl folder.id
    collapsed.incl ErrorsFoldId
    collapsed.incl FeaturedFoldId
    collapsed.incl SearchFoldId

proc toggleFold*(all = false) =
  ## `z`: close / open the folder of the selected SOURCES row (a feed selects its folder first, so the selection stays
  ## visible); `Z`: close every folder, or open all when some are closed.
  ## Input:  all: false = `z`, true = `Z`
  ## Output: collapsed, the selected row and the lists; settings.json written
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
  ## Makes the font larger or smaller.
  ## Input:  delta: points, negative = smaller
  ## Output: fontPt (8-40) set and saved
  fontPt = clamp(fontPt + delta, 8, 40)
  applyFont()
  savePrefs()

proc actionRange(count: int): Slice[int] =
  ## What r / s / x act on: the `V` range, else `count` headlines from the selected one; empty: the selected one alone.
  ## Input:  count: the typed count, 0 or 1 = none
  ## Output: indexes into view; the `V` mark is ended
  if storyMarkId != 0:
    result = markedStories()
    storyMarkId = 0
  elif count > 1 and selectedStoryIndex < view.len:
    result = selectedStoryIndex .. min(view.high, selectedStoryIndex + count - 1)
  else: result = 1 .. 0

proc toggleRead*(count = 0) =
  ## `r`: marks the headline read or unread; several as toggleReadRange does.
  ## Input:  count: the typed count, 0 = none
  ## Output: the read state in list and store, an undo entry
  let range = actionRange(count)
  if range.len > 0: toggleReadRange(range)
  elif selectedStoryIndex < view.len:
    let story = view[selectedStoryIndex]
    markRead(selectedStoryIndex, not story.read)
    pushUndo(UndoEntry(kind: ukRead, ids: @[story.id], flag: story.read, label: (if story.read: tr("marked unread: $1", [story.title]) else: tr("marked read: $1", [story.title]))))

proc toggleStar*(count = 0) =
  ## `s`: gives the headline a star or takes it off; several as toggleStarRange does.
  ## Input:  count: the typed count, 0 = none
  ## Output: the star in list and store, an undo entry
  let range = actionRange(count)
  if range.len > 0: toggleStarRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    pushUndo(UndoEntry(kind: ukStar, id: view[selectedStoryIndex].id, label: (if view[selectedStoryIndex].starred: tr("unstarred: $1", [title]) else: tr("starred: $1", [title]))))
    database.toggleStar(view[selectedStoryIndex].id)
    view[selectedStoryIndex].starred = not view[selectedStoryIndex].starred
    reloadCounts()

proc toggleLater*(count = 0) =
  ## `x`: puts the headline on the read-later list or takes it off; several as toggleLaterRange does.
  ## Input:  count: the typed count, 0 = none
  ## Output: the read-later time in list and store, an undo entry, statusMessage
  let range = actionRange(count)
  if range.len > 0: toggleLaterRange(range)
  elif selectedStoryIndex < view.len:
    let title = view[selectedStoryIndex].title
    if view[selectedStoryIndex].later > 0: setLater(selectedStoryIndex, 0, tr("off later: $1", [title]))
    else: setLater(selectedStoryIndex, nowUnix(), tr("read later: $1", [title]))

proc toggleMarkedView(kind: NavKind) =
  ## S / X: to the STARRED / READ LATER row, again: back to ALL.
  ## Input:  kind: nkStar or nkLater
  ## Output: the selected row, the story list rebuilt
  selectedNavIndex = (if nav[selectedNavIndex].kind == kind: 0 else: 1 + ord(kind) - ord(nkStar))
  ensureNavVisible()
  query = ""
  rebuildView(0)

proc toggleStarredView*() =
  ## `S`: to the STARRED row, again: back to ALL.
  ## Input:  none (the selected row)
  ## Output: the selected row, the story list rebuilt
  toggleMarkedView(nkStar)

proc toggleLaterView*() =
  ## `X`: to the READ LATER row, again: back to ALL.
  ## Input:  none (the selected row)
  ## Output: the selected row, the story list rebuilt
  toggleMarkedView(nkLater)

proc sortByTime*() =
  ## Back to the normal order of the headlines, newest first.
  ## Input:  none
  ## Output: sortCol, sortRev, the list rebuilt, settings.json written, statusMessage
  sortCol = scNone
  sortRev = false
  rebuildView()
  savePrefs()
  statusMessage = tr("sort: $1", [sortName(scNone)])

proc cycleSort*() =
  ## `t`: the next order, time -> age -> source -> headline -> time.
  ## Input:  none (sortCol)
  ## Output: the next order set (sortBy, sortByTime)
  if sortCol == SortCol.high: sortByTime()
  else: sortBy(succ(sortCol))

proc copyLink*() =
  ## Copies the address of the selected story.
  ## Input:  none (selectedStoryIndex)
  ## Output: the address in the clipboard, statusMessage
  if selectedStoryIndex < view.len:
    toClipboard(database.storyBody(view[selectedStoryIndex].id).url)
    statusMessage = tr("link copied")
