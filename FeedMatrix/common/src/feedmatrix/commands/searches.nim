## Saved searches, the rows under / SEARCH in SOURCES: `/words > name` saves one, :ren renames it (:del: see deletion).
##
## Input:  the words and the name typed in the `/` line; a search's id and its new name.
## Output: savedSearches in the shared state and settings.json, the rows of SOURCES, a status message.
import std/[strutils, sets]
import ../cmdline/cmdline, ../state/state, ../model/model
from ../prefs/prefs import SavedSearch
import gettext_i18n

useDomain "feedmatrix"

proc searchNamed(name: string): int =
  ## Index into savedSearches (case ignored), -1 = none.
  ## Input:  name: the search's name
  ## Output: the index, -1 = none
  result = -1
  for index, search in savedSearches:
    if cmpIgnoreCase(search.name, name) == 0: return index

proc saveSearch*(words, name: string) =
  ## Saves the search and selects its row; a search of that name gets the new words. Ends the search typed.
  ## Input:  words: what is searched; name: its name in SOURCES
  ## Output: savedSearches and settings.json, its row selected, statusMessage; without words nothing is saved
  query = ""
  if words.len == 0:
    statusMessage = tr("type the words before the >:  /words > name")
    rebuildView(0)
    return
  jumps.note(shownSource)
  let at = searchNamed(name)
  var id = 1'i64
  if at >= 0:
    id = savedSearches[at].id
    savedSearches[at].words = words
  else:
    for search in savedSearches: id = max(id, search.id + 1)
    savedSearches.add SavedSearch(id: id, name: name, words: words)
  collapsed.excl SearchFoldId
  statusMessage = tr("search saved: $1", [name])
  savePrefs()
  reloadCounts()
  for index, row in nav:
    if row.kind == nkSearch and row.id == id: selectedNavIndex = index
  ensureNavVisible()
  viewKey = ""   # the same row with other words is a new view
  rebuildView(0)
  firstVisibleStoryIndex = 0
  jumps.note(shownSource)

proc renameSearch*(id: int64, name: string) =
  ## Gives a saved search another name.
  ## Input:  id: the search's id; name: the new name
  ## Output: savedSearches and settings.json, statusMessage; nothing when another search has that name
  let taken = searchNamed(name)
  if taken >= 0 and savedSearches[taken].id != id:
    statusMessage = tr("there is already a search named $1", [name])
    return
  for search in savedSearches.mitems:
    if search.id != id: continue
    statusMessage = tr("renamed $1 to $2", [search.name, name])
    search.name = name
  savePrefs()
  reloadCounts()
