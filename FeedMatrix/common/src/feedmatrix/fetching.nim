## Fetching (own fetcher or the feed daemon), settings.json / feeds.json reloads, the settings window.
import std/[times, sets, strutils, tables]
import feedlink, feedbackend
import queries/queries, refresh/refresh, feedsfile/feedsfile
from sqlite import exec
import reader2/[daemonfeed, settings, settingsdlg]
import win, prefs, logwin
import state, model
import gettext_i18n

useDomain "feedmatrix"

proc turnIcon(seconds: float) =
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

proc linkConfig*(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 120, appId: AppId, workDir: workDir, intervalMinutes: 0, maxAgeDays: 0,   # 0: the daemon decides when feeds are fetched
             setting: daemon.setting, remoteUrl: daemon.url, remoteToken: daemon.token,
             remoteInsecure: daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: database.toEntries(),
             hwnd: int(hwnd), notify: wake)

proc reloadFeedsFile*(startup = false) =
  ## feeds.json changed (or is read at start): the store is made to match it. At start nothing is reloaded, appInit does.
  let text = try: readFile(feedsPath) except CatchableError: return
  if text == feedsSeen: return
  feedsSeen = text
  let applied = database.applyFeedsJson(text)
  if not applied.ok:
    statusMessage = tr("feeds.json not applied: $1", [applied.error])
    return
  if startup: feedsFileWins = applied.added + applied.removed + applied.changed > 0
  else:
    reloadCounts()
    rebuildView()
    recomputeHeat()
    linkSetFeeds(database.toEntries())
    if applied.added > 0 and linkBuiltinActive(): startRefreshNow()
  statusMessage = tr("feeds.json: $1 added, $2 removed, $3 changed", [$applied.added, $applied.removed, $applied.changed])

proc reloadPrefsFile*() =
  ## settings.json changed: font, page text and daemon follow it.
  let text = try: readFile(prefsPath) except CatchableError: return
  if text == prefsSeen: return
  prefsSeen = text
  let parsed = parsePrefs(text)
  if not parsed.ok:
    statusMessage = tr("settings.json is not valid JSON, the settings stay as they are")
    return
  let loadedPrefs = parsed.prefs
  if loadedPrefs.font != fontName or loadedPrefs.fontPt != fontPt:
    fontName = loadedPrefs.font
    fontPt = loadedPrefs.fontPt
    applyFont()
  if loadedPrefs.readView != $defaultView:
    defaultView = parseEnum[ReadView](loadedPrefs.readView, rvAuto)
    readFor = 0                         # shown again in the new view
  wrapHeadlines = loadedPrefs.wrapHeadlines
  feedBars = loadedPrefs.feedBars
  if loadedPrefs.rankFeeds != rankFeeds or loadedPrefs.featuredCount != featuredCount:
    rankFeeds = loadedPrefs.rankFeeds
    featuredCount = loadedPrefs.featuredCount
    rankSnap.clear()
    reloadCounts()
  if loadedPrefs.showErrors != showErrors:
    showErrors = loadedPrefs.showErrors
    reloadCounts()
  navCols = loadedPrefs.navCols
  readPct = loadedPrefs.readPct
  fetchWorkers = loadedPrefs.fetchWorkers   # used from the next refresh on
  blindSearch = loadedPrefs.blindSearch
  if loadedPrefs.theme != themeName: setTheme(loadedPrefs.theme)
  if loadedPrefs.language != languageName: setLanguage(loadedPrefs.language)
  if loadedPrefs.daemon != daemon:
    daemon = loadedPrefs.daemon
    daemonRowid = 0
    restartLink(linkConfig())

var daemonInfo: seq[feedbackend.FeedInfo]   # the daemon's per-feed state (check intervals for the settings window)

proc daemonError(info: feedbackend.FeedInfo): string =
  ## feed.error for a feed the daemon fetches: its HTTP status and failures in a row ("" = fine or not fetched yet).
  if info.disabled: return "disabled by the feed daemon" & (if info.httpStatus > 0: " (HTTP " & $info.httpStatus & ")" else: "")
  if info.consecutiveErrors <= 0 and info.httpStatus < 400: return ""   # 404s are counted apart by the daemon: the status tells
  result = if info.httpStatus > 0 and info.httpStatus notin 200 .. 399: "HTTP " & $info.httpStatus else: "fetch failed"
  if info.consecutiveErrors > 1: result.add " (" & $info.consecutiveErrors & "x in a row)"

proc daemonTime*(iso: string): int64 =
  ## The daemon's "2026-11-21T17:09:58Z" (UTC) as unix time; 0 when empty or not in that form.
  try: parse(iso, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).toTime().toUnix() except CatchableError: 0'i64

proc takeDaemonErrors() =
  ## The daemon's per-feed state shows in feed.error (⚠ ERRORS, red dot, header count) as the own fetcher's does.
  var errors: seq[tuple[url, error: string, lastFetch: int64]]
  for info in daemonInfo:
    if info.hasState: errors.add (info.url, daemonError(info), daemonTime(info.lastFetch))
  if database.setFeedErrors(errors):
    reloadCounts()
    rebuildView()

proc forFeedMatrix(line: string, urls: HashSet[string]): bool =
  ## Daemon log lines that concern the FeedMatrix: its own feeds ("feed <url>: ...") and the lines about the FeedMatrix itself.
  let logText = if line.len > 21: line[21 .. ^1] else: line   # after "yyyy-MM-dd HH:mm:ss  "
  if logText.startsWith("feedmatrix:") or logText.startsWith("registered feedmatrix "): return true
  if not logText.startsWith("feed "): return false
  let colon = logText.find(": ", 5)
  colon > 5 and logText[5 ..< colon] in urls

var lastInfoAsk = 0.0
var lastErrorsTake = 0.0

proc countFetchedSince*(infos: seq[feedbackend.FeedInfo], markIso: string): tuple[count: int, newest: string] =
  ## Feeds the daemon fetched after `markIso` (its ISO times compare as strings) and the latest fetch time seen.
  result.newest = markIso
  for info in infos:
    if info.hasState and info.lastFetch > markIso:
      inc result.count
      if info.lastFetch > result.newest: result.newest = info.lastFetch

proc daemonBusy() =
  ## The header counter stays 20 s after the last growth; DaemonTimer asks for fresh numbers meanwhile. After a quiet
  ## spell the next fetching starts a new count.
  if epochTime() > daemonShownUntil:
    daemonFetched = 0
    daemonNew = 0
  daemonShownUntil = epochTime() + 20
  setTimer(DaemonTimer, 2000)

proc daemonTick*() =
  linkRequestInfo()
  if epochTime() > daemonShownUntil: killTimer(DaemonTimer)

proc daemonWatch*() =
  ## At start: the daemon is probably fetching right now; watch it for 30 s, longer while it keeps going.
  daemonMark = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  daemonShownUntil = epochTime() + 30
  setTimer(DaemonTimer, 2000)

proc daemonFeedsArrived*(feeds: seq[FeedEntry]) =
  ## The daemon's feed list differs from the program's. Normally it is adopted; after feeds.json was edited while
  ## FeedMatrix was closed the file wins once, else the daemon's stale list would bring removed feeds back.
  if feedsFileWins:
    feedsFileWins = false
    linkSetFeeds(database.toEntries())
    return
  var known = initHashSet[string]()
  for entry in feeds: known.incl entry.url
  for feed in feedList:   # feeds added while the daemon was away are subscribed now
    if feed.url notin known: linkAddFeed(feed.url, feed.title)
  if database.adoptDaemonFeeds(feeds):
    reloadCounts()
    writeFeedsFile()

proc takeDaemonInfo(info: typeof(daemonInfo)) =
  ## The daemon's feed state: counts what it fetched since the last look, takes over its errors.
  daemonInfo = info
  if linkBuiltinActive(): return
  let seen = countFetchedSince(daemonInfo, daemonMark)
  if seen.count > 0:
    daemonBusy()
    daemonFetched += seen.count
    daemonMark = seen.newest
  if epochTime() - lastErrorsTake > 30:   # the 2 s asks of DaemonTimer need no DB pass each
    lastErrorsTake = epochTime()
    takeDaemonErrors()

proc takeDaemonStories(event: LinkEvent) =
  # an external daemon hands the articles over, so does the Linux daemon (also local); the local Windows daemon
  # writes them into feeds.db
  var added = if event.articles.len > 0: database.storeArticles(event.articles) else: 0
  if daemon.setting != dsRemote:
    let merged = database.mergeDaemonRows(daemonDbPath(workDir), daemonRowid)
    added += merged.added
    daemonRowid = merged.lastRowid
  if added > 0:
    daemonBusy()
    daemonNew += added
    turnIcon(3)   # the daemon does not report its fetching, only the new stories (they also end a refresh's 30 s)
    reloadCounts()
    rebuildView()
    recomputeHeat()
  linkAck(event.upTo)

proc takeLog(event: LinkEvent) =
  var urls = initHashSet[string]()
  for feed in feedList: urls.incl feed.url
  logAdd(event.log, proc (line: string): bool = forFeedMatrix(line, urls))

proc takeMode(mode: typeof(LinkEvent().mode)) =
  ## The program fetches itself from now on, or the daemon does.
  if mode == fmBuiltin:
    startRefreshNow(manual = false)
    return
  # the own last fetch's errors are stale; the daemon's come with its next feed info
  database.exec("UPDATE feed SET error = '' WHERE error != ''")
  reloadCounts()

proc takeEvent(event: LinkEvent) =
  feedStatus = event.status
  if event.infoValid: takeDaemonInfo(event.info)
  if event.logValid: takeLog(event)
  if event.modeChanged or event.newData: linkRequestInfo()   # the intervals are known before the settings are opened
  if event.feedsChanged: daemonFeedsArrived(event.feeds)
  if event.modeChanged: takeMode(event.mode)
  if event.newData: takeDaemonStories(event)

proc collectLink*() =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  if not linkBuiltinActive() and epochTime() - lastInfoAsk > 10:   # a feed can fail with no new stories: ask for the daemon's feed state now and then
    lastInfoAsk = epochTime()
    linkRequestInfo()
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    takeEvent(event)

proc lookChanged(look: LookSettings): bool =
  let readingFont = look.fonts[colReading]
  readingFont.font != fontName or readingFont.size != fontPt or look.readView != $defaultView or
    look.wrapHeadlines != wrapHeadlines or look.density != density or look.feedBars != feedBars or
    look.rankFeeds != rankFeeds or look.markAboveRead != markAboveRead or look.navCols != navCols or
    look.readPct != readPct or look.blindSearch != blindSearch or look.theme != themeName

proc applyLook(look: LookSettings) =
  let readingFont = look.fonts[colReading]
  wrapHeadlines = look.wrapHeadlines
  density = clamp(look.density, 0, Densities.high)
  feedBars = look.feedBars
  markAboveRead = look.markAboveRead
  if look.rankFeeds != rankFeeds:
    rankFeeds = look.rankFeeds
    rankSnap.clear()
    reloadCounts()
  navCols = clamp(look.navCols, NavCols.a, NavCols.b)
  readPct = clamp(look.readPct, ReadPcts.a, ReadPcts.b)
  blindSearch = look.blindSearch
  if look.theme != themeName: setTheme(look.theme)
  fontName = readingFont.font; fontPt = clamp(readingFont.size, 8, 40)
  if look.readView != $defaultView:
    defaultView = parseEnum[ReadView](look.readView, rvAuto)
    readFor = 0
  applyFont(); savePrefs()

proc onSettingsOk*(dialogResult: SettingsResult) =
    if lookChanged(dialogResult.look): applyLook(dialogResult.look)
    if dialogResult.feedsChanged:
      database.applyFeedRows(dialogResult.feeds)
      selectedNavIndex = 0
      reloadCounts()
      rebuildView(0)
      writeFeedsFile()
    if dialogResult.daemon != daemon:
      daemon = dialogResult.daemon
      savePrefs()
      daemonRowid = 0                  # a different daemon, a different feeds.db position
      restartLink(linkConfig())
    if dialogResult.feedsChanged:
      linkSetFeeds(database.toEntries())     # after a restart too: restartLink drops queued commands
      if linkBuiltinActive(): startRefreshNow()
    invalidate()

proc openSettings*() =
  var look = defaultLook()
  look.fonts[colReading] = ColumnFont(font: fontName, size: fontPt)
  look.readView = $defaultView
  look.wrapHeadlines = wrapHeadlines
  look.density = density
  look.feedBars = feedBars
  look.rankFeeds = rankFeeds
  look.markAboveRead = markAboveRead
  look.navCols = navCols
  look.readPct = readPct
  look.blindSearch = blindSearch
  look.theme = themeName
  linkRequestInfo()   # fresher intervals the next time
  showSettings(hwnd, database.feedRows(), daemon, look, onSettingsOk, lookTab = false, displayTab = true, settingsFile = prefsPath, onLog = openLogWindow,
               appId = AppId, daemonInfo = (if linkBuiltinActive(): @[] else: daemonInfo), autostartName = "feedmatrix")
