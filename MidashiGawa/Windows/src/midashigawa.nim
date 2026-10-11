## Application entry point: loads config, creates the ticker window,
## schedules feed refreshes, wires settings and position persistence.

import std/[tables, sets, sequtils, times, os]
import winim/lean
import feedlink, feedbackend
import midashigawa/[config, model, fetcher, tickerwindow, tickerlayout, theme, autostart, daemonfeed, i18n, feedlog]
import feedcore/identity
import midashigawa/dialogs/[popupmenu, settingsdialog, debugdialog, feedlogdialog, wincontrols]

var cfg: Config
var feedStates: Table[string, FeedState]
var lastGoodItems: Table[string, seq[FeedItem]]
var daemonRowid: int64          # highest feeds.db rowid already in lastGoodItems (daemon mode)
var daemonInfo: seq[FeedInfo]   # the daemon's per-feed state, for the debug window

proc configuredMaxAge(): int =
  config.configuredMaxAgeSeconds(cfg.oldAfterDays, cfg.oldAfterHours)

proc removeAfterSecs(): int =
  config.removeAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc dimOldAfterSecs(): int =
  config.dimOldAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc monitorNameAt(x, y: int32): string =
  var point = POINT(x: x, y: y)
  let monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)
  var monitorInfo: MONITORINFOEXW
  monitorInfo.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(monitor, cast[ptr MONITORINFO](addr monitorInfo)) != 0:
    result = ""
    for c in monitorInfo.szDevice:
      if c == 0: break
      result.add(char(c.int and 0xFF))
  else:
    result = ""

proc monitorRect(name: string): RECT =
  ## Returns the desktop rect of the monitor whose device name matches `name`.
  ## Falls back to primary monitor rect if not found.
  result = RECT(left:0, top:0, right:1920, bottom:1080)
  # Enumerate monitors via EnumDisplayMonitors callback is complex;
  # for simplicity use MonitorFromPoint on primary if name lookup fails.
  let monitor = MonitorFromPoint(POINT(x:0,y:0), MONITOR_DEFAULTTOPRIMARY)
  var monitorInfo: MONITORINFOEXW
  monitorInfo.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(monitor, cast[ptr MONITORINFO](addr monitorInfo)) != 0:
    result = monitorInfo.rcMonitor

proc isOnScreen(x, y: int32): bool =
  ## True if the point is within any connected monitor.
  let monitor = MonitorFromPoint(POINT(x: x, y: y), MONITOR_DEFAULTTONULL)
  monitor != 0

proc resolveStartPos(): tuple[x, y: int32] =
  var ax, ay: int32
  if cfg.screenName.len == 0:
    ax = cfg.windowX.int32
    ay = cfg.windowY.int32
  else:
    let rect = monitorRect(cfg.screenName)
    ax = (rect.left + cfg.windowX).int32
    ay = (rect.top + cfg.windowY).int32
  if not isOnScreen(ax, ay):
    # Saved monitor gone — fall back to primary top-left
    let rect = monitorRect("")
    ax = rect.left.int32 + 200
    ay = rect.top.int32 + 200
  (ax, ay)

proc savePosition() =
  let (x, y, w) = getWindowPos()
  let name = monitorNameAt(x.int32, y.int32)
  let rect = monitorRect(name)
  cfg.windowX    = x - rect.left.int
  cfg.windowY    = y - rect.top.int
  cfg.screenName = name
  cfg.tickerWidth = w
  saveConfig(cfg)

var pendingRefresh, pendingBypassSchedule, pendingBypassDisabled: bool

proc activeFeedKeys(): HashSet[string] =
  ## Keys of every headline currently listed in some feed, including ones
  ## "remove old items" hides -- their first-seen times must survive saving.
  result = initHashSet[string]()
  for items in lastGoodItems.values:
    for headline in items:
      result.incl itemKey(headline)

const SchedulerTickMinutes = 1
  ## The OS timer's fixed heartbeat: real per-feed cadence (global default or
  ## a per-feed override, see config.effectiveRefreshMinutes) is entirely
  ## enforced by FeedState.nextEligibleCheck/isDue, not by this timer's
  ## period, so it just needs to tick often enough for that to feel prompt.

proc doRefresh(bypassSchedule = false, bypassDisabled = false) =
  ## bypassSchedule: fetch every enabled feed now regardless of its
  ## per-feed adaptive "next eligible check" (startup, settings-saved, and
  ## the manual menu refresh all need this -- a cold in-memory cache on
  ## startup, or a feed the user just added/edited, shouldn't wait for its
  ## next scheduled tick). bypassDisabled: also retry a feed that's been
  ## disabled after repeated 404/410s -- the manual menu "Refresh" only, the
  ## sole recovery path given there's no UI to show/clear feed health.
  ## Own fetching (feedcore) runs only while feedlink says the builtin way is active; with the daemon a
  ## manual/forced refresh is passed on to it, the articles arrive through onFeedLink.
  if not linkBuiltinActive():
    if bypassSchedule:
      logEvent("Refresh requested, passed on to the feed daemon")
      refreshFeedLogDialog()
      linkRefresh()
    return
  let seenKeys = toHashSet(toSeq(gState.seenTimes.keys))
  var feedIntervalSec: Table[string, int]
  for feed in cfg.feeds:
    feedIntervalSec[feed.url] = effectiveRefreshMinutes(feed, cfg.refreshIntervalMinutes) * 60
  let policy = FetchPolicy(
    timeoutSec:        cfg.feedTimeoutSec,
    maxItemsPerFeed:   cfg.maxItemsPerFeed,
    maxAgeSeconds:     0,
    bypassSchedule:    bypassSchedule,
    bypassDisabled:    bypassDisabled,
    notFoundThreshold: cfg.feedDisableAfterNotFoundCount,
    baseIntervalSec:   cfg.refreshIntervalMinutes * 60,
    feedIntervalSec:   feedIntervalSec,
    userAgent:         if cfg.userAgent.len > 0: cfg.userAgent else: DefaultUserAgent,
    proxy:             cfg.proxyServer,
    maxWorkers:        cfg.parallelRequests,
  )
  let urls = enabledUrls(cfg.feeds)
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  if fetchAllAsync(urls, states, seenKeys, policy, wakeWindow, int(gState.hwnd)):
    logEvent("Fetch started: " & $urls.len & " feeds" & (if bypassSchedule: " (forced)" else: ""))
    refreshFeedLogDialog()
  else:
    # A fetch is still running; onFetchDone re-issues this once it lands.
    pendingRefresh        = true
    pendingBypassSchedule = pendingBypassSchedule or bypassSchedule
    pendingBypassDisabled = pendingBypassDisabled or bypassDisabled

proc themePalette(c: Config): Palette =
  resolvePalette(c.themeKind, c.customBg, c.customText, c.customAccent, c.customHighlight, systemUsesDark())

proc applyTheme(c: Config) =
  ## Ticker palette plus the dialogs'/popup menu's light-dark mode. Always
  ## applied (not only on a change) so Cancel undoes a live preview.
  setTheme(themePalette(c))
  setDialogTheme(if c.themeKind == tkSystem: -1
                 elif isDark(c.themeKind, c.customBg, false): 1 else: 0)

proc feedMinItems(): Table[string, int] =
  ## Per feed URL: how many newest headlines survive age removal.
  for feed in cfg.feeds:
    result[feed.url] = effectiveMinItems(feed, cfg.minItemsPerFeed)

proc redisplay() =
  ## Re-lays out the ticker from the cached items (a rename or feed toggle needs no fetch).
  setHeadlines(markHighlights(cfg.feeds, cfg.highlightKeywords,
    filterExcluded(cfg.feeds, cfg.globalFilters,
      withFeedNames(cfg.feeds, mergeResults(enabledUrls(cfg.feeds), @[], lastGoodItems)),
      cfg.wholeWordKeywords),
    cfg.wholeWordKeywords), feedMinItems())

proc applyLanguageTexts() =
  ## The ticker's render thread must not call tr: it gets the placeholder texts as values.
  gState.textNoFeeds     = tr("No feeds configured. Add one in Settings.")
  gState.textLoading     = tr("Loading feeds...")
  gState.textNoHeadlines = tr("No headlines available. Check your feeds in Settings.")

proc applyConfig(prev: Config) =
  ## Applies cfg, touching only what differs from `prev` -- the settings
  ## dialog calls this on every Apply/OK/Cancel, usually with little changed.
  if cfg.language != prev.language:
    setLanguage(cfg.language)
    applyLanguageTexts()        # menus and dialogs opened from now on; the ticker texts follow on the next frame
    requestRender()
  setScrollSpeed(cfg.scrollSpeedPxPerSec)
  gState.enabledFeedCount = enabledUrls(cfg.feeds).len
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  if ageSettingsChanged(prev, cfg):
    requestRender()   # dimming is evaluated per frame; just redraw
  setShowAddedTime(cfg.timestampMode != tmNone, cfg.timestampMode == tmPublish)
  setOpacity(cfg.windowOpacity)
  applyTheme(cfg)
  setPerformance(cfg.maxFps, cfg.pauseOnHover, cfg.pauseOnFullscreen)
  if cfg.autostart != prev.autostart:
    setAutostart(cfg.autostart)
  if cfg.alwaysOnTop != prev.alwaysOnTop:
    setAlwaysOnTop(cfg.alwaysOnTop)
  if gState.hwnd != 0 and cfg.tickerWidth != prev.tickerWidth:
    SetWindowPos(gState.hwnd, 0, 0, 0, cfg.tickerWidth.int32, gState.winH,
                  SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    gState.winW = cfg.tickerWidth.int32
  if cfg.fontFamily != gState.fontFamily or cfg.fontPointSize != gState.fontPointSize:
    gState.fontFamily    = cfg.fontFamily
    gState.fontPointSize = cfg.fontPointSize
    applyFont(gState)
var mainHwnd: HWND

proc onSettingsSaved(newCfg: Config) =
  let prev = cfg
  cfg = newCfg
  # the feed log window saves its own geometry; the dialog's copy may be stale
  cfg.logX = prev.logX; cfg.logY = prev.logY
  cfg.logWidth = prev.logWidth; cfg.logHeight = prev.logHeight
  saveConfig(cfg)
  applyConfig(prev)
  # Only a change to what gets fetched or filtered needs new data right away.
  if fetchSetChanged(prev.feeds, cfg.feeds): linkSetFeeds(toEntries(cfg.feeds))   # the daemon takes over the new list
  if fetchSetChanged(prev.feeds, cfg.feeds) or cfg.maxItemsPerFeed != prev.maxItemsPerFeed or
     cfg.feedTimeoutSec != prev.feedTimeoutSec or ageSettingsChanged(prev, cfg) or
     cfg.userAgent != prev.userAgent or cfg.proxyServer != prev.proxyServer or
     cfg.parallelRequests != prev.parallelRequests:
    doRefresh(bypassSchedule = true)
  elif feedNamesChanged(prev.feeds, cfg.feeds) or cfg.globalFilters != prev.globalFilters or
       cfg.highlightKeywords != prev.highlightKeywords or cfg.wholeWordKeywords != prev.wholeWordKeywords or
       cfg.minItemsPerFeed != prev.minItemsPerFeed:
    redisplay()
  refreshDebugDialog()

proc onSettingsPreview(newCfg: Config) =
  setOpacity(newCfg.windowOpacity)
  applyTheme(newCfg)

proc doQuit() =
  stopLink()   # the thread only; the daemon keeps serving the ticker
  savePosition()
  saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
  if gState.hwnd != 0:
    DestroyWindow(gState.hwnd)

proc formatTime(t: Time): string =
  if t == fromUnix(0): tr("never")
  else: t.local().format("yyyy-MM-dd HH:mm:ss")

proc formatAge(secs: int64): string =
  let hours = secs div 3600
  let minutes = (secs mod 3600) div 60
  if hours > 0: trf("{0}h{1}m", hours, minutes)
  else: trf("{0}m", minutes)

proc formatDebugInfo(): string =
  result.add(tr("Config file") & ": " & configFile() & "\r\n")
  result.add(tr("Seen items file") & ": " & seenKeysFile() & "\r\n")
  result.add(tr("Feed state file") & ": " & feedStateFile() & "\r\n")
  result.add(tr("Feed source") & ": " & (if gState.feedSource.len > 0: gState.feedSource else: tr("(deciding)")) & "\r\n")
  result.add("\r\n" & feedSummary(cfg.feeds) & ":\r\n")
  let suppressed = suppressedHeadlines()
  let active      = activeHeadlines()
  let cutoff      = removeAfterSecs()
  let now         = getTime()
  for feed in cfg.feeds:
    let url = feed.url
    result.add("\r\n" & url & (if feed.customName.len > 0: "  (" & feed.customName & ")" else: "") &
               (if feed.enabled: "" else: "  [" & tr("turned off") & "]") & "\r\n")
    if feedStates.hasKey(url):
      let state = feedStates[url]
      result.add("  " & tr("status") & ": " & $state.lastStatus)
      if state.disabled: result.add("  [" & tr("DISABLED") & "]")
      result.add("\r\n  " & tr("last checked") & ": " & formatTime(state.lastCheckedAt))
      result.add("\r\n  " & tr("last success") & ": " & formatTime(state.lastSuccessAt))
      let updated =
        if state.lastCheckedAt != state.lastSuccessAt: tr("no (last check failed)")
        elif state.consecutiveNoChangeCount == 0: tr("yes")
        else: tr("no (unchanged)")
      result.add("\r\n  " & tr("updated last check") & ": " & updated)
      result.add("\r\n  " & tr("next check") & ": " & formatTime(state.nextEligibleCheck))
      result.add("\r\n  " & trf("consecutive errors: {0}  no-change: {1}  404s: {2}",
                  state.consecutiveErrorCount, state.consecutiveNoChangeCount, state.consecutive404Count) & "\r\n")
    elif not linkBuiltinActive() and daemonInfo.anyIt(it.url == url):
      for info in daemonInfo:
        if info.url == url: result.add(debugLines(info))
    else:
      result.add("  " & tr("(not yet checked)") & "\r\n")
    if not cfg.removeOldItems:
      discard # "remove old items" is off -- nothing is ever suppressed by age
    else:
      let feedSuppressed = suppressed.filterIt(it.feedUrl == url)
      if feedSuppressed.len > 0:
        result.add("  " & tr("suppressed (older than cutoff)") & ": " & $feedSuppressed.len & "\r\n")
        for item in feedSuppressed:
          result.add("    - " & item.title & "  (" & trf("age: {0}", formatAge(item.ageSecs)) & ")\r\n")
      else:
        result.add("  " & tr("suppressed: none") & "\r\n")
    if not cfg.removeOldItems:
      result.add("  " & tr("time until suppressed: n/a (remove old items is off)") & "\r\n")
    else:
      let feedActive = active.filterIt(it.feedUrl == url)
      if feedActive.len > 0:
        result.add("  " & tr("time until suppressed") & ":\r\n")
        for headline in feedActive:
          let ageTime   = if cfg.ageBasis == "added": headline.firstSeenTime else: headline.publishedTime
          let remaining = max(int64(cutoff) - (now - ageTime).inSeconds, 0'i64)
          result.add("    - " & headline.title & "  (" & formatAge(remaining) & ")\r\n")
      else:
        result.add("  " & tr("time until suppressed: (no active headlines)") & "\r\n")

proc openDebug() =
  linkRequestInfo()   # refreshes daemonInfo for the next update of the window
  showDebugDialog(mainHwnd, formatDebugInfo, cfg.debugWidth, cfg.debugHeight,
    proc(w, h: int) =
      cfg.debugWidth  = w
      cfg.debugHeight = h
      saveConfig(cfg))

proc openSettings() =
  linkRequestInfo()   # the daemon's per-feed status for the Status column
  showSettingsDialog(mainHwnd, cfg, onSettingsSaved, onSettingsPreview)

proc main() =
  migrateConfigDir()
  cfg = loadConfig()
  feedLogOpener = proc(owner: HWND) =
    showFeedLogDialog(mainHwnd, cfg.logX, cfg.logY, cfg.logWidth, cfg.logHeight,
      proc(x, y, w, h: int) =
        cfg.logX = x; cfg.logY = y
        cfg.logWidth = w; cfg.logHeight = h
        saveConfig(cfg))
  initLanguages(cfg.language, @[getAppDir() / "lang", getConfigDir() / "midashigawa" / "lang"])
  applyLanguageTexts()
  gState.seenTimes     = loadSeenItems()
  gState.hasLoadedOnce = gState.seenTimes.len > 0
  gState.enabledFeedCount = enabledUrls(cfg.feeds).len
  feedStates = pruneFeedStates(loadFeedStates(), allUrls(cfg.feeds))

  registerClasses()

  let (startX, startY) = resolveStartPos()
  mainHwnd = createTickerWindow(startX, startY, cfg.tickerWidth.int32,
                                 cfg.fontFamily, cfg.fontPointSize,
                                 cfg.scrollSpeedPxPerSec, cfg.alwaysOnTop,
                                 cfg.windowOpacity, themePalette(cfg))
  applyTheme(cfg)
  setPerformance(cfg.maxFps, cfg.pauseOnHover, cfg.pauseOnFullscreen)
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  gState.showAddedTime   = cfg.timestampMode != tmNone
  gState.showPublishedTime = cfg.timestampMode == tmPublish
  setRefreshInterval(SchedulerTickMinutes)

  gState.onFetchDone = proc() =
    let (ready, results) = pollResults()
    if ready:
      for fetchResult in results:
        feedStates[fetchResult.url] = fetchResult.newState
        logEvent(fetchResult.url & ": " &
          (if not fetchResult.ok: "ERROR " & fetchResult.error
           elif fetchResult.notModified: "not modified"
           else: "OK, " & $fetchResult.items.len & " items"))
      logEvent("Fetch finished: " & $results.len & " feeds checked")
      refreshFeedLogDialog()
      feedStates = pruneFeedStates(feedStates, allUrls(cfg.feeds))
      saveFeedStates(feedStates)
      let merged = mergeResults(enabledUrls(cfg.feeds), results, lastGoodItems)
      # keep each feed's Status column and learned channel title current
      if learnFeedMeta(cfg.feeds, toResults(results), merged): saveConfig(cfg)
      setHeadlines(markHighlights(cfg.feeds, cfg.highlightKeywords,
        filterExcluded(cfg.feeds, cfg.globalFilters, withFeedNames(cfg.feeds, merged), cfg.wholeWordKeywords),
        cfg.wholeWordKeywords), feedMinItems())
      saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
      refreshDebugDialog()
      if pendingRefresh:
        let bypassSchedule = pendingBypassSchedule
        let bypassDisabled = pendingBypassDisabled
        pendingRefresh        = false
        pendingBypassSchedule = false
        pendingBypassDisabled = false
        doRefresh(bypassSchedule = bypassSchedule, bypassDisabled = bypassDisabled)

  gState.onRefreshTimer = proc() =
    doRefresh()

  gState.onFeedLink = proc() =
    ## Events of the feedlink thread: which way is active, new articles from the daemon, feed-list changes.
    while true:
      let (ok, event) = linkPoll()
      if not ok: break
      gState.feedSource = localizeFeedText(event.status)
      if event.modeChanged or event.newData:
        logEvent("Feed daemon: " & event.status &
                 (if event.newData: " (new articles)" else: ""))
        refreshFeedLogDialog()
      if event.feedsChanged and adoptDaemonFeeds(cfg.feeds, event.feeds):
        saveConfig(cfg)
        redisplay()
      if event.infoValid:
        daemonInfo = event.info
        if applyInfo(cfg.feeds, event.info): saveConfig(cfg)
      if event.modeChanged:
        if event.notice.len > 0: showNotice(gState, localizeFeedText(event.notice) & "\r\n" & localizeFeedText(event.status))   # short, non-modal
        if event.mode == fmBuiltin: doRefresh(bypassSchedule = true)   # the own fetching takes over now
        else: linkRequestInfo()
      if event.newData or (event.modeChanged and event.mode == fmDaemon):
        # the DB is read in full when daemon mode starts (lastGoodItems is not persisted), then incrementally
        let (rows, lastRowid) = readDaemonRows(daemonRowid)
        daemonRowid = lastRowid
        discard mergeDaemonItems(lastGoodItems, rows, cfg.maxItemsPerFeed)
        redisplay()
        saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
        if event.newData: linkAck(event.upTo)   # the articles are in the ticker: acknowledge exactly that far
        linkRequestInfo()
      refreshDebugDialog()

  gState.onSettingChange = proc() =
    if cfg.themeKind == tkSystem: applyTheme(cfg)   # Windows switched light/dark

  gState.onGeomChanged = proc() =
    savePosition()

  gState.onHamburger = proc(x, y: int32) =
    showPopupMenu(mainHwnd, x, y, cfg.alwaysOnTop)

  # which way fetches (daemon or the own feedcore loop) is decided on the feedlink thread; its first event
  # (onFeedLink) starts the own fetching when there is no daemon
  createDir(daemonWorkDir())
  startLink(LinkConfig(appId: DaemonAppId, workDir: daemonWorkDir(), intervalMinutes: cfg.refreshIntervalMinutes,
                       maxAgeDays: 0, setting: (if cfg.useDaemon: dsAuto else: dsNever), feeds: toEntries(cfg.feeds),
                       hwnd: int(mainHwnd), msg: uint32(WmFeedLink)))

  # Message loop — also handles menu commands
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    # Menu commands (from the hamburger menu)
    if msg.message == WM_COMMAND:
      case LOWORD(msg.wParam)
      of IDM_REFRESH:
        doRefresh(bypassSchedule = true, bypassDisabled = true)
      of IDM_ONTOP:
        cfg.alwaysOnTop = not cfg.alwaysOnTop
        setAlwaysOnTop(cfg.alwaysOnTop)
        saveConfig(cfg)
      of IDM_SETTINGS:
        openSettings()
      of IDM_DEBUG:
        openDebug()
      of IDM_QUIT:
        doQuit()
      else: discard

    TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)


when isMainModule:
  main()
