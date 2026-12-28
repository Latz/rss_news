## :go and :stale: jumping to a feed, folder or category of SOURCES.
##
## Input:  a name (:go), a feed address (goFeedUrl), a number of days (:stale).
## Output: the selected row, its headlines, the focus and the jump list in the shared state; for :stale the feeds in the picker;
##         a status message when there is nothing to go to.
import std/[strutils, sequtils]
from std/unicode import nil
from feedseeker import FoundFeed
import queries/queries
import ../cmdline/cmdline
import ../state/state, ../model/model
import gettext_i18n

useDomain "feedmatrix"

proc goTo(found: int, name: string) =
  ## Selects SOURCES row `found` (-1: not listed, `name` says which) with the focus on its headlines, as Enter there.
  ## Input:  found: index into nav, -1 = not listed; name: for the message
  ## Output: selection, scroll position, focus and jump list; or statusMessage
  if found < 0:
    statusMessage = tr("$1 is not listed (folder closed or nothing unread: z / e)", [name])
    return
  jumps.note(shownSource)
  if found != selectedNavIndex:
    selectedNavIndex = found
    query = ""
    rebuildView(0)
    firstVisibleStoryIndex = 0
  let rows = max(1, layoutNavRows)   # the row in the middle of SOURCES, as far as the list's ends allow
  firstVisibleNavIndex = clamp(found - rows div 2, 0, max(0, nav.len - rows))
  navFree = false
  focus = pStories
  jumps.note(shownSource)

proc isCategory(index: int, name: string): bool =
  ## `name` is Categories[index], in English or the program's language; case ignored, also of letters like Ä.
  ## Input:  index: index into Categories; name: what was typed
  ## Output: true: it names this category
  let typed = unicode.toLower(name)
  typed in [unicode.toLower(Categories[index]), unicode.toLower(categoryNames()[index])]

proc goCmd*(args: seq[string]) =
  ## :go <name>: the feed, folder or category (ALL, STARRED, READ LATER, FEATURED, ERRORS, SEARCH, ALERTS) or saved search of that name in SOURCES
  ## (case ignored); a feed also listed under ★ FEATURED / ⚠ ERRORS is taken in its folder (the tree comes last in nav).
  ## Input:  args: the words of the name
  ## Output: the row selected (goTo), or statusMessage
  let name = args.join(" ")
  if name.len == 0:
    statusMessage = tr("usage: :go <feed, folder or category>")
    return
  var found = -1
  for index, row in nav:
    if row.kind in {nkFeed, nkFolder, nkSearch}:
      if cmpIgnoreCase(row.label, name) == 0: found = index
    elif isCategory(ord(row.kind), name) and found < 0: found = index   # a feed of that name wins
  if found < 0 and not (savedSearches.anyIt(cmpIgnoreCase(it.name, name) == 0) or
                        feedTitles.anyIt(cmpIgnoreCase(it, name) == 0) or folderNames.anyIt(cmpIgnoreCase(it, name) == 0) or
                        toSeq(0 .. Categories.high).anyIt(isCategory(it, name))):
    statusMessage = tr("no feed, folder or category named $1", [name])
  else: goTo(found, name)

proc goFeedUrl*(url, title: string) =
  ## The feed with this address in SOURCES (its folder's row, as :go).
  ## Input:  url: the feed's address; title: for the message when it is not listed
  ## Output: the row selected (goTo), or statusMessage
  var found = -1
  for index, row in nav:
    if row.kind == nkFeed and row.url == url: found = index
  goTo(found, title)

proc goAlertStory*(id: int64) =
  ## A story of the window with the new alert stories: ALERTS in SOURCES with this headline selected, READ shows it.
  ## Input:  id: the story's id
  ## Output: selection and focus (goTo), or statusMessage when ALERTS is empty by now
  let found = nav.mapIt(it.kind).find(nkAlerts)
  goTo(found, tr("ALERTS"))
  if found < 0: return
  query = ""
  listFree = false
  rebuildView(id)
  picked = currentId() == id   # read meanwhile and not listed: another one is selected, that one is not read

proc staleCmd*(args: seq[string]) =
  ## :stale [days]: the feeds without a story for that many days (90), stalest first, in the picker; Enter goes there.
  ## Input:  args: the number of days, may be empty
  ## Output: `picker` open with the feeds, or statusMessage
  var days = 90
  if args.len > 0:
    try: days = max(1, parseInt(args[0]))
    except ValueError:
      statusMessage = tr("usage: :stale [days]")
      return
  let now = nowUnix()
  picker.setLen(0)
  for feed in database.staleFeeds(now - days.int64 * 86400):
    picker.add FoundFeed(title: feed.title, url: feed.url, kind: (if feed.newest == 0: tr("none") else: ageStr(now - feed.newest)))
  if picker.len == 0:
    statusMessage = trn("every feed has a story from the last $1 day", "every feed has a story from the last $1 days", days, days)
    return
  pickerSel = 0
  pickerGo = true
  pickerSite = trn("$1 feed without a story for $2", "$1 feeds without a story for $2", picker.len, picker.len, trn("$1 day", "$1 days", days, days))
