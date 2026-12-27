## The settings window: opened with the current settings, its result applied.
##
## Input:  the settings in the shared state, the feeds in the database; what the window returns after OK (onSettingsOk).
## Output: the new settings in the shared state and settings.json, changed feeds in the database and feeds.json, the feed link
##         restarted for another daemon.
import std/[strutils, tables]
import feedlink
import queries/queries
import reader2/daemonfeed, reader2/settings, reader2/settingsdlg
import win, logwin
import ../state/state, ../model/model
import ownfetch, daemonevents

proc lookChanged(look: LookSettings): bool =
  ## The settings window's display page differs from the settings in use.
  ## Input:  look: the page's values
  ## Output: true: something was changed
  let readingFont = look.fonts[colReading]
  readingFont.font != fontName or readingFont.size != fontPt or look.readView != $defaultView or
    look.wrapHeadlines != wrapHeadlines or look.density != density or look.feedBars != feedBars or
    look.rankFeeds != rankFeeds or look.markAboveRead != markAboveRead or look.navCols != navCols or
    look.readPct != readPct or look.blindSearch != blindSearch or look.theme != themeName

proc applyLook(look: LookSettings) =
  ## Takes over the display page of the settings window.
  ## Input:  look: the page's values
  ## Output: the settings of the shared state, font and theme set, settings.json written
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
    ## The settings window was closed with OK: takes over display, feeds and daemon settings.
    ## Input:  dialogResult: what the window returned
    ## Output: the shared state, store, feeds.json, settings.json and feed link brought up to date, a repaint request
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
  ## Opens the settings window with the current settings.
  ## Input:  none (the shared state)
  ## Output: the window; onSettingsOk gets its result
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
