## The STORIES list: the headlines of the selected source or of the search, their order, the range marked with `V`.
##
## Input:  the selected source, search, filter, muted words and order from the shared state; the stories from the database.
## Output: view and the selected headline in the shared state; creditDwell: a feed's use counted in the database.
import std/[strutils, sets, algorithm, sequtils, times]
import store/store, queries/queries
import ../state/state
from ../cmdline/cmdline import splitSearch
import sources, listrows
import gettext_i18n

useDomain "feedmatrix"

proc currentId*(): int64 =
  ## The selected story.
  ## Input:  none (view, selectedStoryIndex)
  ## Output: its id, 0 = none
  (if selectedStoryIndex < view.len: view[selectedStoryIndex].id else: 0)

proc creditDwell*() =
  ## The headline that was selected for DwellSecs (keyboard reading) counts as one use of its feed; mouse picks were credited by the click.
  ## Input:  none (selSince, selectedStoryIndex)
  ## Output: the feed's rank in the store, selSince = 0
  if selSince > 0 and not selMouse and selectedStoryIndex < view.len and epochTime() - selSince >= DwellSecs:
    database.bumpRank(view[selectedStoryIndex].feedId, nowUnix())
  selSince = 0

proc sortUp*(): bool =
  ## The direction of the arrow beside the sorted column's title.
  ## Input:  none (sortCol, sortRev)
  ## Output: true: it points up
  (sortCol in {scAge, scSource, scTitle}) != sortRev

proc sortView*() =
  ## Sorts the headlines by the chosen column; equal ones newest first.
  ## Input:  none (sortCol, sortRev)
  ## Output: view; unchanged in the normal order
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
  ## Input:  old: the list shown before
  ## Output: view with these headlines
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
  ## Input:  none (storyMarkId, selectedStoryIndex)
  ## Output: indexes into view
  if storyMarkId != 0:
    for index, story in view:
      if story.id == storyMarkId:
        return min(index, selectedStoryIndex) .. max(index, selectedStoryIndex)
  1 .. 0

proc storyOrder(): StoryOrder =
  ## The order the database sorts in: by age it does, so that a longer list only grows at its end.
  ## Input:  none (sortCol, sortRev)
  ## Output: see StoryOrder
  if sortCol != scAge: soDefault elif sortRev: soOldest else: soNewest

proc storiesOf(row: NavRow, searching: bool): seq[StoryRow] =
  ## The stories of the source, or those the search finds, without the :mute words.
  ## Input:  row: the row of SOURCES; searching: true = the search in `query` counts, not the row
  ## Output: moreStories; the stories, at most viewLimit, in the order of the query: newest first (or by age, as sorted), a search by best match, READ LATER by when they were put there
  let order = storyOrder()
  if searching: result = database.storiesByIds(database.searchStories(splitSearch(query).words, viewLimit))
  elif row.kind == nkFeatured:
    let ids = featuredIds()
    if ids.len > 0: result = database.stories(unreadOnly = unreadOnly, feedIds = ids, limit = viewLimit, order = order)
  else:
    result = database.stories(feedId = (if row.kind == nkFeed: row.id else: 0), unreadOnly = unreadOnly,
                              starredOnly = row.kind == nkStar, laterOnly = row.kind == nkLater, failedOnly = row.kind == nkErrors, alertsOnly = row.kind == nkAlerts, folderId = (if row.kind == nkFolder: row.id else: 0), match = searchMatch(row),
                              limit = viewLimit, order = order)
  moreStories = result.len >= viewLimit
  if muted.len > 0: result.keepItIf(it.starred or it.later > 0 or not isMuted(it.title, muted))

proc leftEmptyRow(row: NavRow): bool =
  ## Another source than the one shown is selected now, and that one has no unread stories: with hideEmpty its row goes, ALERTS always.
  ## Input:  row: the row selected now
  ## Output: true: SOURCES has to be loaded again
  sourceKey(row) != shownSource and
    nav.anyIt((it.kind == nkAlerts or hideEmpty and it.kind in {nkFeed, nkFolder}) and it.unread == 0 and sourceKey(it) == shownSource)

proc rowOf(stories: seq[StoryRow], id: int64): int =
  ## Where a story stands in a list.
  ## -1 if it is not listed.
  ## Input:  stories: the list; id: the story's id
  ## Output: the index, -1 = not in it
  result = -1
  for index, story in stories:
    if story.id == id: result = index

proc rebuildView*(keep = currentId()) =
  ## The story list of the selected source (or the search), sorted; `keep` stays selected when it is still in it.
  ## Input:  keep: the id of the story to keep selected, 0 = the first one, and the list is short again
  ## Output: view, viewKey, shownSource, selectedStoryIndex and the scroll position
  var row = nav[selectedNavIndex]
  if leftEmptyRow(row):
    shownSource = ""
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
  if keep == 0: viewLimit = ListStep
  view = storiesOf(row, searching)
  if storyMarkId != 0 and (not sameView or not view.anyIt(it.id == storyMarkId)): storyMarkId = 0
  if sameView and unreadOnly and not searching: keepReadRows(old)
  viewKey = key
  sortView()
  selectedStoryIndex = max(0, view.rowOf(keep))
  if listFree and sameView: firstVisibleStoryIndex = clamp(firstVisibleStoryIndex, 0, max(0, view.high))   # a refresh does not undo wheel scrolling
  else: ensureVisible()

proc growView*(): bool =
  ## Loads twice as many headlines; the selected one and the scroll position stay.
  ## Input:  none (moreStories, sortCol, query)
  ## Output: view, viewLimit; false: nothing done, the list is complete or its order would put the new ones between the old
  ##         ones, where a click (mark above read) would mark them unseen
  # shortcut: by source or headline only the loaded stories are sorted; sorting all in the database took 0.3-1.7 s for 245 000,
  # upgrade: an index on the sorted column
  if not moreStories or sortCol in {scSource, scTitle} or (sortCol != scNone and query.strip().len > 0): return false
  viewLimit *= 2
  rebuildView(if view.len > 0: currentId() else: -1)   # 0 would make the list short again
  true

proc growNearEnd*() =
  ## Loads more headlines when the selection or the rows shown come within a page of the list's end.
  ## Input:  none (selection, scroll position, layout)
  ## Output: see growView; nothing while the scrollbar is dragged: the thumb would run away from the mouse
  while dragging != 3 and max(selectedStoryIndex, firstVisibleStoryIndex + listRows()) + listRows() >= view.len and growView(): discard

proc sortName*(column: SortCol): string =
  ## The name of an order in the program's language.
  ## Input:  column: the column
  ## Output: the text
  case column
  of scAge: tr("age")
  of scSource: tr("source")
  of scTitle: tr("headline")
  of scNone: tr("time")

proc sortBy*(column: SortCol) =
  ## A column title was clicked / its key pressed; the same column again reverses the order.
  ## Input:  column: the column, scNone is ignored
  ## Output: sortCol, sortRev, the list rebuilt, settings.json written, statusMessage
  if column == scNone: return
  if sortCol == column: sortRev = not sortRev
  else:
    sortCol = column
    sortRev = false
  rebuildView()
  savePrefs()
  statusMessage = tr("sort: $1", [sortName(column) & " " & (if column == scAge: (if sortUp(): tr("newest first") else: tr("oldest first"))
                                                            else: (if sortUp(): "A-Z" else: "Z-A"))])
