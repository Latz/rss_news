## Fetching by the program itself, and the refresh key.
##
## Input:  the feeds in the database, whether the user asked for it; the progress of the running fetch (collectRefresh).
## Output: new stories in the database, the lists rebuilt; the progress in the top strip and taskbar, the turning icon, a status
##         message. refreshNow asks the feed daemon when that one fetches.
import std/times
import feedlink
import refresh/refresh, queries/queries
import win
import ../state/state, ../model/model
import alerting
import gettext_i18n

useDomain "feedmatrix"

proc turnIcon*(seconds: float) =
  ## The icon's colours turn for `seconds` (and while the own fetching runs); IconTimer stops itself.
  ## Input:  seconds: how long, 0 = only while fetching
  ## Output: iconTurnUntil, IconTimer set
  iconTurnUntil = epochTime() + seconds
  setTimer(IconTimer, 100)

var newestBefore = 0'i64   # the newest story id when the running fetch began: one alert for all it brings

proc startRefreshNow*(manual = true) =
  ## Starts the program's own fetching, unless it is running.
  ## Input:  manual: true = asked for by the user, false = by the clock
  ## Output: refreshing, lastRefresh, the timers set
  if refreshing: return
  lastRefresh = epochTime()
  newestBefore = database.newestStoryId()
  if database.startRefresh(stateFile, defaultPolicy(manual, fetchWorkers), wakeContext, int(hwnd)):
    refreshing = true
    setTimer(RefreshTimer, 500)   # the fetcher notifies only at the end: show progress
    turnIcon(0)                   # the icon's colours turn while fetching

proc collectRefresh*() =
  ## Takes over the progress of the own fetching.
  ## Input:  none (pollRefresh)
  ## Output: lists reloaded now and then, refreshInfo and refreshing
  let poll = database.pollRefresh()
  if poll.changed: reloadPending = true
  if poll.ready and alertNew(newestBefore, lastRefresh - startedAt < StartSecs): reloadPending = true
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
  ## F5: fetches the feeds now, by the program itself or by the daemon.
  ## Input:  none (linkBuiltinActive)
  ## Output: a refresh started, or asked from the daemon with a statusMessage
  if linkBuiltinActive(): startRefreshNow()
  else:
    linkRefresh()
    turnIcon(30)   # the FeedMatrix asks the daemon again after 3, 10 and 30 s (feedbackend FollowUpDelaysMs)
    statusMessage = tr("refresh asked from the feed daemon")
