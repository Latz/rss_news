## Application entry point: loads config, creates the ticker window,
## schedules feed refreshes, wires settings and position persistence.

import std/[tables, sets, sequtils, times]
import winim/lean
import infodrift/[config, model, fetcher, tickerwindow, tickerlayout, theme, autostart, timefmt]
import infodrift/dialogs/[popupmenu, settingsdialog, debugdialog, readlaterbox, wincontrols, glasspalette]

var cfg: Config                                     # the live settings (saved on every change)
var feedStates: Table[string, FeedState]            # per-feed cache/backoff state, by URL
var lastGoodItems: Table[string, seq[Headline]]     # last successful items per feed, shown when a fetch is skipped or fails

proc configuredMaxAge(): int =
  ## The "old after" setting in seconds.
  config.configuredMaxAgeSeconds(cfg.oldAfterDays, cfg.oldAfterHours)

proc removeAfterSecs(): int =
  ## Age limit for removing items (0 = off).
  config.removeAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc dimOldAfterSecs(): int =
  ## Age limit for dimming items (0 = off).
  config.dimOldAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc monitorNameAt(x, y: int32): string =
  ## Device name (e.g. "\\.\DISPLAY1") of the monitor nearest to a screen point.
  var point = POINT(x: x, y: y)
  let monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST)
  var monitorInfo: MONITORINFOEXW
  monitorInfo.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(monitor, cast[ptr MONITORINFO](addr monitorInfo)) != 0:
    result = ""
    for deviceChar in monitorInfo.szDevice:
      if deviceChar == 0: break
      result.add(char(deviceChar.int and 0xFF))
  else:
    result = ""

proc monitorRect(name: string): RECT =
  ## Returns the desktop rect of the monitor whose device name matches `name`.
  ## Falls back to primary monitor rect if not found.
  discard name
  result = RECT(left:0, top:0, right:1920, bottom:1080)
  # Enumerate monitors via EnumDisplayMonitors callback is complex;
  # for simplicity use MonitorFromPoint on primary if name lookup fails.
  # (Currently `name` is not used: always the primary monitor's rect.)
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
  ## Absolute screen position for the window at startup, from the saved position
  ## (relative to its monitor when one was recorded).
  var absoluteX, absoluteY: int32   # absolute desktop coordinates
  if cfg.screenName.len == 0:
    absoluteX = cfg.windowX.int32
    absoluteY = cfg.windowY.int32
  else:
    let rect = monitorRect(cfg.screenName)
    absoluteX = (rect.left + cfg.windowX).int32
    absoluteY = (rect.top + cfg.windowY).int32
  if not isOnScreen(absoluteX, absoluteY):
    # Saved monitor gone — fall back to primary top-left
    let rect = monitorRect("")
    absoluteX = rect.left.int32 + 200
    absoluteY = rect.top.int32 + 200
  (absoluteX, absoluteY)

proc savePosition() =
  ## Stores the window position (relative to its monitor) and width in the config file.
  let (x, y, w) = getWindowPos()
  let name = monitorNameAt(x.int32, y.int32)
  let rect = monitorRect(name)
  cfg.windowX    = x - rect.left.int
  cfg.windowY    = y - rect.top.int
  cfg.screenName = name
  cfg.tickerWidth = w
  saveConfig(cfg)

# A refresh requested while a fetch is still running is remembered here and re-issued
# by onFetchDone (with the bypass flags of all requests merged).
var pendingRefresh, pendingBypassSchedule, pendingBypassDisabled: bool

proc activeFeedKeys(): HashSet[string] =
  ## Keys of every headline currently listed in some feed, including ones
  ## "remove old items" hides -- their first-seen times must survive saving.
  result = initHashSet[string]()
  for items in lastGoodItems.values:
    for headline in items:
      result.incl headlineKey(headline)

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
  # per-feed polling interval (own setting or the global one) in seconds
  let seenKeys = toHashSet(toSeq(gState.seenTimes.keys))
  var feedIntervalSec: Table[string, int]
  for feed in cfg.feeds:
    feedIntervalSec[feed.url] = effectiveRefreshMinutes(feed, cfg.refreshIntervalMinutes) * 60
  # settings for this cycle; maxAgeSeconds 0 = don't filter by age at fetch time
  # (removal by age happens later in setHeadlines)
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
  # feeds without cached items must not send If-None-Match (a 304 would leave them blank)
  let urls = enabledUrls(cfg.feeds)
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  if not fetchAllAsync(urls, states, seenKeys, policy, gState.hwnd, WM_FETCHDONE):
    # A fetch is still running; onFetchDone re-issues this once it lands.
    pendingRefresh        = true
    pendingBypassSchedule = pendingBypassSchedule or bypassSchedule
    pendingBypassDisabled = pendingBypassDisabled or bypassDisabled

proc themePalette(config: Config): Palette =
  ## Palette for the configured theme ("System" follows the current Windows mode).
  resolvePalette(config.themeKind, config.customBg, config.customText, config.customAccent, config.customHighlight, systemUsesDark())

proc applyTheme(config: Config) =
  ## Ticker palette plus the dialogs'/popup menu's light-dark mode. Always
  ## applied (not only on a change) so Cancel undoes a live preview.
  setTheme(themePalette(config))
  setGlassTheme(themePalette(config))
  setDialogTheme(if config.themeKind == tkSystem: -1
                 elif isDark(config.themeKind, config.customBg, false): 1 else: 0)

proc feedMinItems(): Table[string, int] =
  ## Per feed URL: how many newest headlines survive age removal.
  for feed in cfg.feeds:
    result[feed.url] = effectiveMinItems(feed, cfg.minItemsPerFeed)

proc redisplay() =
  ## Re-lays out the ticker from the cached items (a rename or feed toggle needs no fetch).
  setHeadlines(markHighlights(cfg.feeds, cfg.highlightKeywords,
    filterExcluded(cfg.feeds, cfg.globalFilters,
      withFeedNames(cfg.feeds, mergeFetchResults(enabledUrls(cfg.feeds), @[], lastGoodItems)),
      cfg.wholeWordKeywords),
    cfg.wholeWordKeywords), feedMinItems())

proc applyConfig(prev: Config) =
  ## Applies cfg, touching only what differs from `prev` -- the settings
  ## dialog calls this on every Apply/OK/Cancel, usually with little changed.
  # cheap settings are simply re-applied every time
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
  setAlerts(cfg.alertHoldSecs, cfg.alertGlow)
  # the rest only on change: registry write, z-order, window resize, font rebuild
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
var mainHwnd: HWND   # the ticker window; owner of the dialogs

proc onSettingsSaved(newCfg: Config) =
  ## Callback of the settings dialog for Apply/OK (new config) and Cancel (original
  ## config): persist, apply, and refetch or redisplay only if needed.
  let prev = cfg
  cfg = newCfg
  saveConfig(cfg)
  applyConfig(prev)
  # Only a change to what gets fetched or filtered needs new data right away.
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
  ## Live preview while the settings dialog is open (nothing is saved).
  setOpacity(newCfg.windowOpacity)
  applyTheme(newCfg)

proc doQuit() =
  ## Saves position and seen history, then closes the window (which ends the message loop).
  savePosition()
  saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
  if gState.hwnd != 0:
    DestroyWindow(gState.hwnd)

proc formatTime(time: Time): string =
  ## Local date/time for the debug window; "never" for the zero time.
  if time == fromUnix(0): "never"
  else: formatLocalDateTime(time)

proc formatAge(secs: int64): string =
  ## "3h20m" or "45m".
  let hours = secs div 3600
  let minutes = (secs mod 3600) div 60
  if hours > 0: $hours & "h" & $minutes & "m"
  else: $minutes & "m"

proc formatDebugInfo(): string =
  ## Text of the debug window: file locations, then per feed its fetch state and (in
  ## "remove old items" mode) suppressed items and the time left for each headline.
  ## Lines end in CRLF because it goes into a Win32 edit control.
  result.add("Config file:     " & configFile() & "\r\n")
  result.add("Seen items file: " & seenKeysFile() & "\r\n")
  result.add("Feed state file: " & feedStateFile() & "\r\n")
  result.add("\r\n" & feedSummary(cfg.feeds) & ":\r\n")
  let suppressed = suppressedHeadlines()
  let active      = activeHeadlines()
  let cutoff      = removeAfterSecs()
  let now         = getTime()
  for feed in cfg.feeds:
    let url = feed.url
    result.add("\r\n" & url & (if feed.customName.len > 0: "  (" & feed.customName & ")" else: "") &
               (if feed.enabled: "" else: "  [turned off]") & "\r\n")
    if feedStates.hasKey(url):
      let state = feedStates[url]
      result.add("  status: " & $state.lastStatus)
      if state.disabled: result.add("  [DISABLED]")
      result.add("\r\n  last checked: " & formatTime(state.lastCheckedAt))
      result.add("\r\n  last success: " & formatTime(state.lastSuccessAt))
      let updated =
        if state.lastCheckedAt != state.lastSuccessAt: "no (last check failed)"
        elif state.consecutiveNoChangeCount == 0: "yes"
        else: "no (unchanged)"
      result.add("\r\n  updated last check: " & updated)
      result.add("\r\n  next check: " & formatTime(state.nextEligibleCheck))
      result.add("\r\n  consecutive errors: " & $state.consecutiveErrorCount &
                  "  no-change: " & $state.consecutiveNoChangeCount &
                  "  404s: " & $state.consecutive404Count & "\r\n")
    else:
      result.add("  (not yet checked)\r\n")
    if not cfg.removeOldItems:
      discard # "remove old items" is off -- nothing is ever suppressed by age
    else:
      let feedSuppressed = suppressed.filterIt(it.feedUrl == url)
      if feedSuppressed.len > 0:
        result.add("  suppressed (older than cutoff): " & $feedSuppressed.len & "\r\n")
        for item in feedSuppressed:
          result.add("    - " & item.title & "  (age: " & formatAge(item.ageSecs) & ")\r\n")
      else:
        result.add("  suppressed: none\r\n")
    if not cfg.removeOldItems:
      result.add("  time until suppressed: n/a (remove old items is off)\r\n")
    else:
      let feedActive = active.filterIt(it.feedUrl == url)
      if feedActive.len > 0:
        result.add("  time until suppressed:\r\n")
        for headline in feedActive:
          let ageTime   = if cfg.ageBasis == "added": headline.firstSeenTime else: headline.publishedTime
          let remaining = max(int64(cutoff) - (now - ageTime).inSeconds, 0'i64)
          result.add("    - " & headline.title & "  (" & formatAge(remaining) & ")\r\n")
      else:
        result.add("  time until suppressed: (no active headlines)\r\n")

proc openDebug() =
  ## Opens the debug window.
  showDebugDialog(mainHwnd, formatDebugInfo)

proc openSettings() =
  ## Opens the settings dialog.
  showSettingsDialog(mainHwnd, cfg, onSettingsSaved, onSettingsPreview)

proc main() =
  ## Startup: load config and history, create the window, wire the callbacks, start the
  ## first refresh and run the message loop.
  migrateConfigDir()
  migrateAutostart()
  cfg = loadConfig()
  gState.seenTimes     = loadSeenItems()
  gState.hasLoadedOnce = gState.seenTimes.len > 0
  gState.enabledFeedCount = enabledUrls(cfg.feeds).len
  feedStates = pruneFeedStates(loadFeedStates(), allUrls(cfg.feeds))

  # window classes, then the window at its saved position
  registerClasses()

  let (startX, startY) = resolveStartPos()
  mainHwnd = createTickerWindow(startX, startY, cfg.tickerWidth.int32,
                                 cfg.fontFamily, cfg.fontPointSize,
                                 cfg.scrollSpeedPxPerSec, cfg.alwaysOnTop,
                                 cfg.windowOpacity, themePalette(cfg))
  # push the settings into the window state
  applyTheme(cfg)
  setPerformance(cfg.maxFps, cfg.pauseOnHover, cfg.pauseOnFullscreen)
  setAlerts(cfg.alertHoldSecs, cfg.alertGlow)
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  gState.showAddedTime   = cfg.timestampMode != tmNone
  gState.showPublishedTime = cfg.timestampMode == tmPublish
  setRefreshInterval(SchedulerTickMinutes)

  # a fetch cycle finished: store states, merge with cached items, filter, show
  gState.onFetchDone = proc() =
    let (ready, results) = pollResults()
    if ready:
      for fetchResult in results:
        feedStates[fetchResult.url] = fetchResult.newState
      feedStates = pruneFeedStates(feedStates, allUrls(cfg.feeds))
      saveFeedStates(feedStates)
      let merged = mergeFetchResults(enabledUrls(cfg.feeds), results, lastGoodItems)
      # keep each feed's Status column and learned channel title current
      if learnFeedMeta(cfg.feeds, results, merged): saveConfig(cfg)
      setHeadlines(markHighlights(cfg.feeds, cfg.highlightKeywords,
        filterExcluded(cfg.feeds, cfg.globalFilters, withFeedNames(cfg.feeds, merged), cfg.wholeWordKeywords),
        cfg.wholeWordKeywords), feedMinItems())
      saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
      refreshDebugDialog()
      # a refresh was requested while this fetch ran: start it now
      if pendingRefresh:
        let bypassSchedule = pendingBypassSchedule
        let bypassDisabled = pendingBypassDisabled
        pendingRefresh        = false
        pendingBypassSchedule = false
        pendingBypassDisabled = false
        doRefresh(bypassSchedule = bypassSchedule, bypassDisabled = bypassDisabled)

  # scheduler tick: only feeds that are due are actually fetched
  gState.onRefreshTimer = proc() =
    doRefresh()

  gState.onSettingChange = proc() =
    if cfg.themeKind == tkSystem: applyTheme(cfg)   # Windows switched light/dark

  gState.onGeomChanged = proc() =
    savePosition()

  # hamburger click or right-click: open the popup menu at that position
  gState.onHamburger = proc(x, y: int32) =
    showPopupMenu(mainHwnd, x, y, cfg.alwaysOnTop, loadReadLater().len)

  doRefresh(bypassSchedule = true)   # initial fetch of all feeds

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
      of IDM_SAVED:
        showReadLaterBox(mainHwnd, gState.palette, cfg.fontFamily)
      of IDM_DEBUG:
        openDebug()
      of IDM_QUIT:
        doQuit()
      else: discard

    # (the message is then dispatched as usual)
    TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)


when isMainModule:
  main()
