## Fetching (own fetcher or the feed daemon), settings.json / feeds.json reloads, the settings window.
import std/[times, sets, strutils, tables]
import feedlink, feedbackend
from feedbackend import fmBuiltin, dsRemote
import queries, refresh, feedsfile
from sqlite import exec
import ../../../../reader2/Windows/src/reader2/[daemonfeed, settings, settingsdlg]
import win, prefs, logwin
import state, model

proc startRefreshNow*(manual = true) =
  if refreshing: return
  lastRefresh = epochTime()
  if db.startRefresh(stateFile, defaultPolicy(manual, fetchWorkers), wakeContext, int(hwnd)):
    refreshing = true
    setTimer(RefreshTimer, 500)   # the fetcher notifies only at the end: show progress

proc collectRefresh*() =
  let c = db.pollRefresh()
  if c.changed: reloadPending = true
  if reloadPending and (c.ready or epochTime() - lastReload > ReloadEverySec):   # not every 500 ms: ~16 ms per reload, 316 in 80 s measured
    reloadPending = false
    lastReload = epochTime()
    reloadCounts()
    rebuildView()
    recomputeHeat()
  if not c.ready:
    refreshInfo = "fetching " & $(c.outcome.feedsOk + c.outcome.feedsFailed) & " feeds, " & $c.outcome.newStories & " new"
    return
  refreshing = false
  refreshInfo = ""
  killTimer(RefreshTimer)
  msg = $c.outcome.newStories & " new stories, " & $c.outcome.feedsFailed & " feeds failed"

proc refreshNow*() =
  if linkBuiltinActive(): startRefreshNow()
  else:
    linkRefresh()
    msg = "refresh asked from the feed daemon"

proc linkConfig*(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 120, appId: AppId, workDir: workDir, intervalMinutes: 0, maxAgeDays: 0,   # 0: the daemon decides when feeds are fetched
             setting: daemon.setting, remoteUrl: daemon.url, remoteToken: daemon.token,
             remoteInsecure: daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: db.toEntries(),
             hwnd: int(hwnd), notify: wake)

proc reloadFeedsFile*(startup = false) =
  ## feeds.json changed (or is read at start): the store is made to match it. At start nothing is reloaded, appInit does.
  let text = try: readFile(feedsPath) except CatchableError: return
  if text == feedsSeen: return
  feedsSeen = text
  let res = db.applyFeedsJson(text)
  if not res.ok:
    msg = "feeds.json not applied: " & res.error
    return
  if not startup:
    reloadCounts()
    rebuildView()
    recomputeHeat()
    linkSetFeeds(db.toEntries())
    if res.added > 0 and linkBuiltinActive(): startRefreshNow()
  msg = "feeds.json: " & $res.added & " added, " & $res.removed & " removed, " & $res.changed & " changed"

proc reloadPrefsFile*() =
  ## settings.json changed: font, page text and daemon follow it.
  let text = try: readFile(prefsPath) except CatchableError: return
  if text == prefsSeen: return
  prefsSeen = text
  let parsed = parsePrefs(text)
  if not parsed.ok:
    msg = "settings.json is not valid JSON, the settings stay as they are"
    return
  let p = parsed.prefs
  if p.font != fontName or p.fontPt != fontPt:
    fontName = p.font
    fontPt = p.fontPt
    applyFont()
  if p.pageText != pageText:
    pageText = p.pageText
    readFor = 0                         # shown again with the new rule
  wrapHeadlines = p.wrapHeadlines
  feedBars = p.feedBars
  if p.rankFeeds != rankFeeds:
    rankFeeds = p.rankFeeds
    rankSnap.clear()
    reloadCounts()
  navCols = p.navCols
  readPct = p.readPct
  fetchWorkers = p.fetchWorkers   # used from the next refresh on
  blindSearch = p.blindSearch
  if p.theme != themeName: setTheme(p.theme)
  if p.daemon != daemon:
    daemon = p.daemon
    daemonRowid = 0
    restartLink(linkConfig())

var daemonInfo: seq[feedbackend.FeedInfo]   # the daemon's per-feed state (check intervals for the settings window)

proc forReader(line: string, urls: HashSet[string]): bool =
  ## Daemon log lines that concern the reader: its own feeds ("feed <url>: ...") and the lines about the reader itself.
  let msg = if line.len > 21: line[21 .. ^1] else: line   # after "yyyy-MM-dd HH:mm:ss  "
  if msg.startsWith("reader:") or msg.startsWith("registered reader "): return true
  if not msg.startsWith("feed "): return false
  let colon = msg.find(": ", 5)
  colon > 5 and msg[5 ..< colon] in urls

proc collectLink*() =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    feedStatus = event.status
    if event.infoValid: daemonInfo = event.info
    if event.logValid:
      var urls = initHashSet[string]()
      for f in feedList: urls.incl f.url
      logAdd(event.log, proc (line: string): bool = forReader(line, urls))
    if event.modeChanged or event.newData: linkRequestInfo()   # the intervals are known before the settings are opened
    if event.feedsChanged:
      var known = initHashSet[string]()
      for e in event.feeds: known.incl e.url
      for f in feedList:   # feeds added while the daemon was away are subscribed now
        if f.url notin known: linkAddFeed(f.url, f.title)
      if db.adoptDaemonFeeds(event.feeds):
        reloadCounts()
        writeFeedsFile()
    if event.modeChanged and event.mode == fmBuiltin: startRefreshNow(manual = false)   # the own fetching takes over
    elif event.modeChanged:
      # the daemon fetches now and reports no per-feed errors: those of the own last fetch are stale
      db.exec("UPDATE feed SET error = '' WHERE error != ''")
      reloadCounts()
    if event.newData:
      var added = 0
      if daemon.setting == dsRemote: added = db.storeArticles(event.articles)
      else: (added, daemonRowid) = db.mergeDaemonRows(daemonDbPath(workDir), daemonRowid)
      if added > 0:
        reloadCounts()
        rebuildView()
        recomputeHeat()
      linkAck(event.upTo)

proc onSettingsOk*(res: SettingsResult) =
    let shown = res.look.fonts[colReading]
    if shown.font != fontName or shown.size != fontPt or res.look.pageText != pageText or res.look.wrapHeadlines != wrapHeadlines or res.look.feedBars != feedBars or res.look.rankFeeds != rankFeeds or
       res.look.navCols != navCols or res.look.readPct != readPct or res.look.blindSearch != blindSearch or res.look.theme != themeName:
      wrapHeadlines = res.look.wrapHeadlines
      feedBars = res.look.feedBars
      if res.look.rankFeeds != rankFeeds:
        rankFeeds = res.look.rankFeeds
        rankSnap.clear()
        reloadCounts()
      navCols = clamp(res.look.navCols, NavCols.a, NavCols.b)
      readPct = clamp(res.look.readPct, ReadPcts.a, ReadPcts.b)
      blindSearch = res.look.blindSearch
      if res.look.theme != themeName: setTheme(res.look.theme)
      fontName = shown.font; fontPt = clamp(shown.size, 8, 40); pageText = res.look.pageText
      applyFont(); savePrefs()
    if res.feedsChanged:
      db.applyFeedRows(res.feeds)
      navSel = 0
      reloadCounts()
      rebuildView(0)
      writeFeedsFile()
    if res.daemon != daemon:
      daemon = res.daemon
      savePrefs()
      daemonRowid = 0                  # a different daemon, a different feeds.db position
      restartLink(linkConfig())
    if res.feedsChanged:
      linkSetFeeds(db.toEntries())     # after a restart too: restartLink drops queued commands
      if linkBuiltinActive(): startRefreshNow()
    invalidate()

proc openSettings*() =
  var look = defaultLook()
  look.fonts[colReading] = ColumnFont(font: fontName, size: fontPt)
  look.pageText = pageText
  look.wrapHeadlines = wrapHeadlines
  look.feedBars = feedBars
  look.rankFeeds = rankFeeds
  look.navCols = navCols
  look.readPct = readPct
  look.blindSearch = blindSearch
  look.theme = themeName
  linkRequestInfo()   # fresher intervals the next time
  showSettings(hwnd, db.feedRows(), daemon, look, onSettingsOk, lookTab = false, displayTab = true, settingsFile = prefsPath, onLog = openLogWindow,
               appId = AppId, daemonInfo = (if linkBuiltinActive(): @[] else: daemonInfo))
