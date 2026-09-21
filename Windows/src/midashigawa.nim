## Application entry point: loads config, creates the ticker window,
## schedules feed refreshes, wires settings and position persistence.

import std/[tables, sets, sequtils, times]
import winim/lean
import midashigawa/[config, model, fetcher, tickerwindow, tickerlayout, theme, autostart]
import midashigawa/dialogs/[popupmenu, settingsdialog, debugdialog, wincontrols]

var cfg: Config
var feedStates: Table[string, FeedState]
var lastGoodItems: Table[string, seq[Headline]]

proc configuredMaxAge(): int =
  config.configuredMaxAgeSeconds(cfg.oldAfterDays, cfg.oldAfterHours)

proc removeAfterSecs(): int =
  config.removeAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc dimOldAfterSecs(): int =
  config.dimOldAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc monitorNameAt(x, y: int32): string =
  var pt = POINT(x: x, y: y)
  let hMon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST)
  var mi: MONITORINFOEXW
  mi.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(hMon, cast[ptr MONITORINFO](addr mi)) != 0:
    result = ""
    for c in mi.szDevice:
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
  let hMon = MonitorFromPoint(POINT(x:0,y:0), MONITOR_DEFAULTTOPRIMARY)
  var mi: MONITORINFOEXW
  mi.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(hMon, cast[ptr MONITORINFO](addr mi)) != 0:
    result = mi.rcMonitor

proc isOnScreen(x, y: int32): bool =
  ## True if the point is within any connected monitor.
  let hMon = MonitorFromPoint(POINT(x: x, y: y), MONITOR_DEFAULTTONULL)
  hMon != 0

proc resolveStartPos(): tuple[x, y: int32] =
  var ax, ay: int32
  if cfg.screenName.len == 0:
    ax = cfg.windowX.int32
    ay = cfg.windowY.int32
  else:
    let rc = monitorRect(cfg.screenName)
    ax = (rc.left + cfg.windowX).int32
    ay = (rc.top + cfg.windowY).int32
  if not isOnScreen(ax, ay):
    # Saved monitor gone — fall back to primary top-left
    let rc = monitorRect("")
    ax = rc.left.int32 + 200
    ay = rc.top.int32 + 200
  (ax, ay)

proc savePosition() =
  let (x, y, w) = getWindowPos()
  let name = monitorNameAt(x.int32, y.int32)
  let rc   = monitorRect(name)
  cfg.windowX    = x - rc.left.int
  cfg.windowY    = y - rc.top.int
  cfg.screenName = name
  cfg.tickerWidth = w
  saveConfig(cfg)

var pendingRefresh, pendingBypassSchedule, pendingBypassDisabled: bool

proc activeFeedKeys(): HashSet[string] =
  ## Keys of every headline currently listed in some feed, including ones
  ## "remove old items" hides -- their first-seen times must survive saving.
  result = initHashSet[string]()
  for items in lastGoodItems.values:
    for h in items:
      result.incl headlineKey(h)

proc doRefresh(bypassSchedule = false, bypassDisabled = false) =
  ## bypassSchedule: fetch every enabled feed now regardless of its
  ## per-feed adaptive "next eligible check" (startup, settings-saved, and
  ## the manual menu refresh all need this -- a cold in-memory cache on
  ## startup, or a feed the user just added/edited, shouldn't wait for its
  ## next scheduled tick). bypassDisabled: also retry a feed that's been
  ## disabled after repeated 404/410s -- the manual menu "Refresh" only, the
  ## sole recovery path given there's no UI to show/clear feed health.
  let seenKeys = toHashSet(toSeq(gState.seenTimes.keys))
  let policy = FetchPolicy(
    timeoutSec:        cfg.feedTimeoutSec,
    maxItemsPerFeed:   cfg.maxItemsPerFeed,
    maxAgeSeconds:     0,
    bypassSchedule:    bypassSchedule,
    bypassDisabled:    bypassDisabled,
    notFoundThreshold: cfg.feedDisableAfterNotFoundCount,
    baseIntervalSec:   cfg.refreshIntervalMinutes * 60,
    userAgent:         if cfg.userAgent.len > 0: cfg.userAgent else: DefaultUserAgent,
    proxy:             cfg.proxyServer,
    maxWorkers:        cfg.parallelRequests,
  )
  let urls = enabledUrls(cfg.feeds)
  let states = withoutConditionalForUncached(feedStates, urls, lastGoodItems)
  if not fetchAllAsync(urls, states, seenKeys, policy, gState.hwnd, WM_FETCHDONE):
    # A fetch is still running; onFetchDone re-issues this once it lands.
    pendingRefresh        = true
    pendingBypassSchedule = pendingBypassSchedule or bypassSchedule
    pendingBypassDisabled = pendingBypassDisabled or bypassDisabled

proc themePalette(c: Config): Palette =
  resolvePalette(c.themeKind, c.customBg, c.customText, c.customAccent, systemUsesDark())

proc applyTheme(c: Config) =
  ## Ticker palette plus the dialogs'/popup menu's light-dark mode. Always
  ## applied (not only on a change) so Cancel undoes a live preview.
  setTheme(themePalette(c))
  setDialogTheme(if c.themeKind == tkSystem: -1
                 elif isDark(c.themeKind, c.customBg, false): 1 else: 0)

proc withFeedNames(results: seq[FeedResult]): seq[FeedResult] =
  ## A feed's custom name replaces its own title as the headline prefix.
  result = results
  for fr in result.mitems:
    let name = customNameFor(cfg.feeds, fr.url)
    if name.len > 0:
      for h in fr.items.mitems: h.feedTitle = name

proc redisplay() =
  ## Re-lays out the ticker from the cached items (a rename or feed toggle needs no fetch).
  setHeadlines(withFeedNames(mergeFetchResults(enabledUrls(cfg.feeds), @[], lastGoodItems)))

proc applyConfig(prev: Config) =
  ## Applies cfg, touching only what differs from `prev` -- the settings
  ## dialog calls this on every Apply/OK/Cancel, usually with little changed.
  setScrollSpeed(cfg.scrollSpeedPxPerSec)
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  if ageSettingsChanged(prev, cfg):
    invalidateStrip()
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
  if cfg.refreshIntervalMinutes != prev.refreshIntervalMinutes:
    setRefreshInterval(cfg.refreshIntervalMinutes)

var mainHwnd: HWND

proc onSettingsSaved(newCfg: Config) =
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
  elif feedNamesChanged(prev.feeds, cfg.feeds):
    redisplay()
  refreshDebugDialog()

proc onSettingsPreview(newCfg: Config) =
  setOpacity(newCfg.windowOpacity)
  applyTheme(newCfg)

proc doQuit() =
  diagLog("doQuit() called (IDM_QUIT via WM_COMMAND)")
  savePosition()
  saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
  if gState.hwnd != 0:
    DestroyWindow(gState.hwnd)

proc formatTime(t: Time): string =
  if t == fromUnix(0): "never"
  else: t.local().format("yyyy-MM-dd HH:mm:ss")

proc formatAge(secs: int64): string =
  let h = secs div 3600
  let m = (secs mod 3600) div 60
  if h > 0: $h & "h" & $m & "m"
  else: $m & "m"

proc formatDebugInfo(): string =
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
      let st = feedStates[url]
      result.add("  status: " & $st.lastStatus)
      if st.disabled: result.add("  [DISABLED]")
      result.add("\r\n  last checked: " & formatTime(st.lastCheckedAt))
      result.add("\r\n  last success: " & formatTime(st.lastSuccessAt))
      let updated =
        if st.lastCheckedAt != st.lastSuccessAt: "no (last check failed)"
        elif st.consecutiveNoChangeCount == 0: "yes"
        else: "no (unchanged)"
      result.add("\r\n  updated last check: " & updated)
      result.add("\r\n  next check: " & formatTime(st.nextEligibleCheck))
      result.add("\r\n  consecutive errors: " & $st.consecutiveErrorCount &
                  "  no-change: " & $st.consecutiveNoChangeCount &
                  "  404s: " & $st.consecutive404Count & "\r\n")
    else:
      result.add("  (not yet checked)\r\n")
    if not cfg.removeOldItems:
      discard # "remove old items" is off -- nothing is ever suppressed by age
    else:
      let feedSuppressed = suppressed.filterIt(it.feedUrl == url)
      if feedSuppressed.len > 0:
        result.add("  suppressed (older than cutoff): " & $feedSuppressed.len & "\r\n")
        for s in feedSuppressed:
          result.add("    - " & s.title & "  (age: " & formatAge(s.ageSecs) & ")\r\n")
      else:
        result.add("  suppressed: none\r\n")
    if not cfg.removeOldItems:
      result.add("  time until suppressed: n/a (remove old items is off)\r\n")
    else:
      let feedActive = active.filterIt(it.feedUrl == url)
      if feedActive.len > 0:
        result.add("  time until suppressed:\r\n")
        for h in feedActive:
          let ageTime   = if cfg.ageBasis == "added": h.firstSeenTime else: h.publishedTime
          let remaining = max(int64(cutoff) - (now - ageTime).inSeconds, 0'i64)
          result.add("    - " & h.title & "  (" & formatAge(remaining) & ")\r\n")
      else:
        result.add("  time until suppressed: (no active headlines)\r\n")

proc openDebug() =
  showDebugDialog(mainHwnd, formatDebugInfo, cfg.debugWidth, cfg.debugHeight,
    proc(w, h: int) =
      cfg.debugWidth  = w
      cfg.debugHeight = h
      saveConfig(cfg))

proc openSettings() =
  showSettingsDialog(mainHwnd, cfg, onSettingsSaved, onSettingsPreview)

proc main() =
  migrateConfigDir()
  cfg = loadConfig()
  gState.seenTimes     = loadSeenItems()
  gState.hasLoadedOnce = gState.seenTimes.len > 0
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
  setRefreshInterval(cfg.refreshIntervalMinutes)

  gState.onFetchDone = proc() =
    let (ready, results) = pollResults()
    if ready:
      for r in results:
        feedStates[r.url] = r.newState
      feedStates = pruneFeedStates(feedStates, allUrls(cfg.feeds))
      saveFeedStates(feedStates)
      let merged = mergeFetchResults(enabledUrls(cfg.feeds), results, lastGoodItems)
      var statusChanged = false
      for r in results:   # keep each feed's Status column current
        for f in cfg.feeds.mitems:
          let status = if r.ok: "OK" else: r.error
          if f.url == r.url and f.lastStatus != status:
            f.lastStatus = status
            statusChanged = true
      for fr in merged:   # learn each feed's own channel title (shown in the feed manager)
        if fr.items.len > 0 and fr.items[0].feedTitle.len > 0:
          for f in cfg.feeds.mitems:
            if f.url == fr.url and f.title != fr.items[0].feedTitle:
              f.title = fr.items[0].feedTitle
              statusChanged = true
      if statusChanged: saveConfig(cfg)
      setHeadlines(withFeedNames(merged))
      saveSeenItems(gState.seenTimes, keep = activeFeedKeys())
      refreshDebugDialog()
      if pendingRefresh:
        let bs = pendingBypassSchedule
        let bd = pendingBypassDisabled
        pendingRefresh        = false
        pendingBypassSchedule = false
        pendingBypassDisabled = false
        doRefresh(bypassSchedule = bs, bypassDisabled = bd)

  gState.onRefreshTimer = proc() =
    doRefresh()

  gState.onSettingChange = proc() =
    if cfg.themeKind == tkSystem: applyTheme(cfg)   # Windows switched light/dark

  gState.onGeomChanged = proc() =
    savePosition()

  gState.onHamburger = proc(x, y: int32) =
    showPopupMenu(mainHwnd, x, y, cfg.alwaysOnTop)

  doRefresh(bypassSchedule = true)
  diagLog("entering message loop, mainHwnd=" & $mainHwnd)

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

  diagLog("message loop exited (WM_QUIT posted) -- process ending normally")

when isMainModule:
  main()
