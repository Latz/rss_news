## Fetching by the program itself, and the refresh key.
##
## Input:  the feeds in the database, whether the user asked for it; the progress of the running fetch (collectRefresh).
## Output: new stories in the database, the lists rebuilt; the progress in the top strip and taskbar, the turning icon, a status
##         message. refreshNow asks the feed daemon when that one fetches.
import std/times
import feedlink
import refresh/refresh
import win
import ../state/state, ../model/model
import gettext_i18n

useDomain "feedmatrix"

proc turnIcon*(seconds: float) =
  ## The icon's colours turn for `seconds` (and while the own fetching runs); IconTimer stops itself.
  iconTurnUntil = epochTime() + seconds
  setTimer(IconTimer, 100)

proc startRefreshNow*(manual = true) =
  if refreshing: return
  lastRefresh = epochTime()
  if database.startRefresh(stateFile, defaultPolicy(manual, fetchWorkers), wakeContext, int(hwnd)):
    refreshing = true
    setTimer(RefreshTimer, 500)   # the fetcher notifies only at the end: show progress
    turnIcon(0)                   # the icon's colours turn while fetching

proc collectRefresh*() =
  let poll = database.pollRefresh()
  if poll.changed: reloadPending = true
  if reloadPending and (poll.ready or epochTime() - lastReload > ReloadEverySec):   # not every 500 ms: ~16 ms per reload, 316 in 80 s measured
    reloadPending = false
    lastReload = epochTime()
    reloadCounts()
    rebuildView()
    recomputeHeat()
  if not poll.ready:
    let fetched = poll.outcome.feedsOk + poll.outcome.feedsFailed
    refreshInfo = trn("fetching $1 feed, $2 new", "fetching $1 feeds, $2 new", fetched, fetched, poll.outcome.newStories)
    fetchProgress(fetched / max(1, feedList.len))
    return
  refreshing = false
  fetchProgress(-1)
  refreshInfo = ""
  killTimer(RefreshTimer)         # IconTimer stops itself
  statusMessage = tr("$1 new stories, $2 feeds failed", [$poll.outcome.newStories, $poll.outcome.feedsFailed])

proc refreshNow*() =
  if linkBuiltinActive(): startRefreshNow()
  else:
    linkRefresh()
    turnIcon(30)   # the FeedMatrix asks the daemon again after 3, 10 and 30 s (feedbackend FollowUpDelaysMs)
    statusMessage = tr("refresh asked from the feed daemon")
