## Application entry point and glue: loads config, creates the ticker
## window, schedules feed refreshes, builds the tray/hamburger menu (they
## share one QMenu), and wires window position persistence through the
## KWin bridge. Position is saved at four points -- right after a
## drag/resize, on SIGTERM/SIGHUP (logout), on the Quit menu action, and on
## the manual "Save Position" action -- see savePosition/doQuit below for
## why the drag-triggered save is the one that actually matters most.

import std/[os, asyncdispatch, options]
from std/posix import onSignal, SIGTERM, SIGHUP
import nimqt
import nimqt/[qapplication, qtimer, qobject, qsystemtrayicon, qmenu, qaction, qpoint,
              qguiapplication, qscreen]
import nimqt/tools/signals
import nimqt/tools/menu
import desktopticker/[config, model, fetcher, tickerwindow, tray, settingsdialog, kwinbridge]

const
  AsyncPollIntervalMs = 25
  TickerHeight = 44
  # The window has to be mapped and known to KWin before a script can
  # position it, and show() only queues that.
  PlaceWindowDelayMs = 600
  # A single drag with a real mouse settles well within this, but testing
  # with synthesized input (see scripts/e2e-test.sh) surfaced a real
  # latency: KWin's scripting API can keep reporting a window's *previous*
  # frameGeometry for a while after an interactive move via
  # startSystemMove() ends -- reading too early silently saves a stale
  # position rather than failing loudly. 400ms wasn't always enough;
  # widened with margin.
  SaveAfterDragDelayMs = 800
  ShutdownPollIntervalMs = 200
  # Feed URLs live-apply on every keystroke (unlike the discrete fields --
  # a combo box or checkbox only changes on an actual selection), so a
  # refetch can't fire immediately on every edit the way it does for those
  # or it'd hammer the network with mostly-invalid partial URLs while
  # someone's still typing. Wait for typing to pause instead.
  FeedsChangedDebounceMs = 1500

nimqt.init
tickerwindow.import_TickerWidget()
settingsdialog.import_SettingsDialog()

let app = newQApplication(commandLineParams())

var cfg = loadConfig()

proc configuredMaxAgeSeconds(): int =
  ## Measured from when the ticker first showed a headline
  ## (TickerWidget.firstSeenTime), not the feed's own publish date -- see
  ## model.nim's firstSeenTime for why. Arithmetic itself lives in
  ## config.nim (pure, tested); this just supplies cfg's current values.
  config.configuredMaxAgeSeconds(cfg.oldAfterDays, cfg.oldAfterHours)

# Both applied in TickerWidget.setHeadlines, not at fetch time -- unlike
# the feed's own publish date, "first seen" isn't known until a headline
# has actually reached the ticker once. Mode-selection logic itself lives
# in config.nim (pure, tested).
proc removeAfterSeconds(): int =
  config.removeAfterSeconds(cfg.removeOldItems, configuredMaxAgeSeconds())

proc dimOldAfterSeconds(): int =
  config.dimOldAfterSeconds(cfg.removeOldItems, configuredMaxAgeSeconds())

proc findScreenByName(name: string): ptr QScreen =
  ## Looks up a currently-connected screen by the name saved in config
  ## (e.g. "DVI-D-1"). Returns nil if unset or the monitor is gone.
  if name.len == 0:
    return nil
  for scr in static_QGuiApplication_screens():
    if ($scr.name()) == name:
      return scr
  return nil

proc screenAtWindowPos(x, y: int): ptr QScreen =
  ## QWidget::screen() doesn't reliably track which monitor a frameless
  ## Tool-flagged window is actually sitting on after it's been moved (it
  ## was observed sticking to one screen regardless of the window's real
  ## position) -- so look it up geometrically from the window's own
  ## coordinates instead of trusting Qt's screen affinity for it.
  result = static_QGuiApplication_screenAt(newQPoint(x.cint, y.cint))
  if result == nil:
    result = static_QGuiApplication_primaryScreen()

proc resolveStartupPosition(): tuple[x, y: int] =
  ## Turns the stored (screen-relative or legacy-absolute) position back
  ## into absolute desktop coordinates for this launch.
  if cfg.screenName.len == 0:
    # No screen recorded yet (fresh install, or an older config from before
    # this existed) -- windowX/Y are already absolute desktop coordinates.
    return (cfg.windowX, cfg.windowY)
  var target = findScreenByName(cfg.screenName)
  if target == nil:
    # That monitor is gone (unplugged, renamed, ...) -- land on the primary
    # screen instead of trusting an offset computed for a different one.
    target = static_QGuiApplication_primaryScreen()
  let geom = target.geometry()
  (geom.x.int + cfg.windowX, geom.y.int + cfg.windowY)

let (startX, startY) = resolveStartupPosition()

# Qt's own move() can't position a window on Wayland, so KWin has to do
# it. Hook that up *before* the window is ever mapped (note setAlwaysOnTop
# below shows it), so KWin places it on the way up -- positioning it
# afterwards leaves it briefly visible wherever KWin's default placement
# put it. No-ops outside KDE/Wayland, where move() already worked.
let useKWinPlacement = kwinAvailable()
if useKWinPlacement:
  installPlacementWatcher(startX, startY)

let win = createTickerWidget(startX, startY, cfg.tickerWidth, TickerHeight)
win.setTickerFont(cfg.fontFamily, cfg.fontPointSize)
win.setScrollSpeed(cfg.scrollSpeedPxPerSec)
win.setClickThrough(cfg.clickThrough)
win.setAlwaysOnTop(cfg.alwaysOnTop)
win.setOldAfterSeconds(dimOldAfterSeconds())
win.setRemoveAfterSeconds(removeAfterSeconds())
win.setAgeBasis(cfg.ageBasis == "added")
win.setSeenItems(loadSeenItems())
win.show()

if useKWinPlacement:
  let placeTimer = newQTimer(cast[ptr QObject](win))
  placeTimer.setSingleShot(true)
  placeTimer.handleSignal0(SIGNAL "timeout()"):
    # Belt and braces if windowAdded didn't catch it, then retire the
    # watcher so it can't yank the window back after a later drag.
    setWindowGeometry(startX, startY)
    unloadKWinScript(PlacementWatcher)
    # Same as position: Qt's own WindowStaysOnTopHint (set on the widget
    # at creation) has no effect on Wayland, so tell KWin directly once
    # the window actually exists for it to find. Can't do this earlier --
    # setAlwaysOnTop above runs before the window is ever mapped.
    setKeepAbove(cfg.alwaysOnTop)
    # Qt::Tool (set at widget creation) is supposed to imply this on its
    # own but doesn't take effect here either -- same fix, same timing.
    setSkipTaskbar(true)
  placeTimer.start(PlaceWindowDelayMs.cint)

var appliedFontFamily = cfg.fontFamily
var appliedFontPointSize = cfg.fontPointSize
var appliedMaxItemsPerFeed = cfg.maxItemsPerFeed
var appliedAgeBasis = cfg.ageBasis
var appliedRemoveOldItems = cfg.removeOldItems
var appliedOldAfterDays = cfg.oldAfterDays
var appliedOldAfterHours = cfg.oldAfterHours
var appliedFeeds = cfg.feeds

proc applyConfigToWindow() =
  ## Pushes the current cfg to the running window. Called after Settings
  ## are saved (live-apply) and doesn't touch position/screen -- those are
  ## only ever set at startup or by an explicit save, never by a settings
  ## change.
  # setTickerFont re-lays-out the headlines and resets scroll position, so
  # only call it when the font actually changed -- otherwise unrelated
  # settings (scroll speed, opacity, ...) would visibly reset the ticker.
  if cfg.fontFamily != appliedFontFamily or cfg.fontPointSize != appliedFontPointSize:
    win.setTickerFont(cfg.fontFamily, cfg.fontPointSize)
    appliedFontFamily = cfg.fontFamily
    appliedFontPointSize = cfg.fontPointSize
  if cfg.maxItemsPerFeed != appliedMaxItemsPerFeed:
    win.setMaxItemsPerFeed(cfg.maxItemsPerFeed)
    appliedMaxItemsPerFeed = cfg.maxItemsPerFeed
  win.setOldAfterSeconds(dimOldAfterSeconds())
  win.setRemoveAfterSeconds(removeAfterSeconds())
  win.setAgeBasis(cfg.ageBasis == "added")
  win.setScrollSpeed(cfg.scrollSpeedPxPerSec)
  win.setClickThrough(cfg.clickThrough)
  win.setTickerWidth(cfg.tickerWidth)

proc doRefresh() =
  ## Fetches all configured feeds and, if it succeeds, updates the ticker
  ## and persists the resulting "seen headline" set. A failed future
  ## (network entirely down, etc.) just leaves the current headlines
  ## displayed rather than clearing them -- and so does a future that
  ## succeeded but had every individual feed fail (e.g. a transient DNS
  ## blip right at startup): without this check that result still reaches
  ## setHeadlines and wipes the ticker to empty, which then sits on
  ## "Loading headlines..." until the next scheduled refresh instead of
  ## just keeping whatever was last shown (or staying in the loading state
  ## if nothing has loaded yet).
  # maxAgeSeconds is always 0 here: age-based filtering happens in
  # TickerWidget.setHeadlines against firstSeenTime, not at fetch time
  # against the feed's own publish date (see removeAfterSeconds above).
  let fut = fetchAllAsync(cfg.feeds, cfg.feedTimeoutSec, cfg.maxItemsPerFeed, 0)
  fut.addCallback proc() {.gcsafe.} =
    {.cast(gcsafe).}:
      if not fut.failed:
        let results = fut.read()
        var anyOk = false
        for feedResult in results:
          if feedResult.ok:
            anyOk = true
            break
        if anyOk:
          win.setHeadlines(results)
          saveSeenItems(win.getSeenItems())

let refreshTimer = newQTimer(cast[ptr QObject](win))
refreshTimer.handleSignal0(SIGNAL "timeout()"):
  doRefresh()

proc restartRefreshTimer() =
  ## Resets the refresh countdown to the current interval -- called after
  ## a manual refresh and after Settings changes, so an interval edit (or
  ## any other setting) takes effect from now rather than waiting out
  ## whatever was left of the old countdown.
  refreshTimer.stop()
  refreshTimer.start((cfg.refreshIntervalMinutes * 60_000).cint)

let feedsChangedTimer = newQTimer(cast[ptr QObject](win))
feedsChangedTimer.setSingleShot(true)
feedsChangedTimer.handleSignal0(SIGNAL "timeout()"):
  doRefresh()

let asyncPollTimer = newQTimer(cast[ptr QObject](win))
asyncPollTimer.handleSignal0(SIGNAL "timeout()"):
  try:
    pollFetch()
    asyncdispatch.poll(0)
  except CatchableError:
    discard
asyncPollTimer.start(AsyncPollIntervalMs.cint)

proc onSettingsSaved(newCfg: Config) =
  ## Passed to showSettingsDialog as its live-apply/save callback -- called
  ## on every field edit (live preview) and on Cancel (to revert), not just
  ## once on OK.
  # Dim mode re-evaluates every headline's old/new status on its own, every
  # repaint (see paintEvent), so a settings change is already live for it.
  # Remove mode isn't: it only filters inside setHeadlines, which normally
  # only runs from a scheduled/manual refresh -- so a basis/threshold
  # change here wouldn't touch already-fetched headlines until the next
  # one, up to refreshIntervalMinutes away. These are discrete fields (a
  # combo box/checkbox/spinbox only changes on an actual edit, not per
  # keystroke), so it's safe to refetch immediately.
  let appliedAgeConfig = Config(ageBasis: appliedAgeBasis, removeOldItems: appliedRemoveOldItems,
                                 oldAfterDays: appliedOldAfterDays, oldAfterHours: appliedOldAfterHours)
  let ageSettingsChanged = config.ageSettingsChanged(newCfg, appliedAgeConfig)
  # Feed URLs have the same "wouldn't take effect until the next scheduled
  # refresh" problem, but the field itself live-applies on every keystroke
  # -- debounce instead of refetching immediately, see FeedsChangedDebounceMs.
  let feedsChanged = newCfg.feeds != appliedFeeds
  cfg = newCfg
  saveConfig(cfg)
  applyConfigToWindow()
  restartRefreshTimer()
  if ageSettingsChanged:
    appliedAgeBasis = cfg.ageBasis
    appliedRemoveOldItems = cfg.removeOldItems
    appliedOldAfterDays = cfg.oldAfterDays
    appliedOldAfterHours = cfg.oldAfterHours
    doRefresh()
  if feedsChanged:
    appliedFeeds = cfg.feeds
    feedsChangedTimer.stop()
    feedsChangedTimer.start(FeedsChangedDebounceMs.cint)

proc openSettings() =
  showSettingsDialog(cfg, onSettingsSaved)

proc storePosition(absX, absY: int) =
  ## Stores an absolute desktop position as an offset within whichever
  ## screen contains it, so it still lands correctly if the monitor layout
  ## changes between runs.
  let scr = screenAtWindowPos(absX, absY)
  let geom = scr.geometry()
  cfg.windowX = absX - geom.x.int
  cfg.windowY = absY - geom.y.int
  cfg.screenName = $scr.name()

proc savePosition() =
  ## Asks KWin where the window really is (Qt's own pos() is frozen at the
  ## startup value on Wayland and can't see drags) and persists that.
  let geom = readWindowGeometry()
  when defined(dtDebugPos):
    stderr.writeLine("savePosition: geom=" & $geom & " kwinAvailable=" & $kwinAvailable())
  if geom.isSome:
    storePosition(geom.get.x, geom.get.y)
    cfg.tickerWidth = geom.get.width
  elif not kwinAvailable():
    # No compositor bridge (non-KDE, or X11): there Qt's own position is
    # meaningful, so use it rather than saving nothing.
    storePosition(win.windowX(), win.windowY())
    cfg.tickerWidth = win.windowWidth()
  else:
    # KWin is present but the read failed. Keep the previously stored
    # position instead of clobbering it with Qt's known-stale value.
    cfg.tickerWidth = win.windowWidth()
  saveConfig(cfg)
  when defined(dtDebugPos):
    stderr.writeLine("savePosition: wrote windowX=" & $cfg.windowX & " windowY=" & $cfg.windowY)

proc doQuit() =
  ## The Quit menu action, and also what the SIGTERM/SIGHUP handler below
  ## falls back to.
  savePosition()
  quit(0)

# Saving after a drag is deferred slightly: the compositor is still
# settling the move when the mouse is released, and the read spawns
# processes, which would hitch the scroll animation mid-gesture.
let saveAfterDragTimer = newQTimer(cast[ptr QObject](win))
saveAfterDragTimer.setSingleShot(true)
saveAfterDragTimer.handleSignal0(SIGNAL "timeout()"):
  savePosition()

win.setOnGeometryChanged(proc() =
  when defined(dtDebugPos):
    stderr.writeLine("onGeometryChanged fired, arming saveAfterDragTimer")
  saveAfterDragTimer.start(SaveAfterDragDelayMs.cint)
)

# Logout/shutdown never runs the Quit menu action, and by the time the
# session tears down KWin may already be gone -- so treat SIGTERM/SIGHUP
# as a last-chance save. The position was almost certainly already
# persisted when the drag ended; this only catches a resize-then-logout
# with no drag in between.
var termRequested: bool = false
onSignal(SIGTERM, SIGHUP):
  # Signal handlers must stay minimal, so just raise a flag and let the
  # timer below do the real work on the main loop.
  termRequested = true

let shutdownTimer = newQTimer(cast[ptr QObject](win))
shutdownTimer.handleSignal0(SIGNAL "timeout()"):
  if termRequested:
    doQuit()
shutdownTimer.start(ShutdownPollIntervalMs.cint)

proc toggleAlwaysOnTop(alwaysOnTop: bool) =
  ## Wired to the "Always on Top" menu item's toggled signal.
  ## Qt's own WindowStaysOnTopHint flag has no effect on this Wayland/KWin
  ## setup (confirmed empirically), so ask KWin directly via setKeepAbove
  ## instead of going through win.setAlwaysOnTop -- which would otherwise
  ## force a pointless unmap/remap (Qt hides a shown widget on a flag
  ## change) that used to risk the window jumping to KWin's default
  ## placement position for no actual on-top benefit. setKeepAbove needs
  ## no remap at all, so none of that applies here. Qt's flag path is kept
  ## for the non-KWin (X11) case, where it already works on its own.
  if useKWinPlacement:
    setKeepAbove(alwaysOnTop)
  else:
    win.setAlwaysOnTop(alwaysOnTop)
  cfg.alwaysOnTop = alwaysOnTop
  saveConfig(cfg)

let trayIcon = newQSystemTrayIcon()
trayIcon.setIcon(makeTrayIcon())
trayIcon.setToolTip(Q "DesktopTicker")

# This single QMenu is shown from two places: the system tray icon
# (setContextMenu below) and the ticker's own hamburger overlay
# (setOnHamburgerClicked further down, which just calls trayMenu.popup at
# the click position) -- so every item here appears in both.
let trayMenu = newQMenu()
trayMenu.makeMenu:
  - "Refresh Now":
      handleTriggered(): doRefresh()
  - "Always on Top" as alwaysOnTopAction:
      setCheckable(true)
      handleToggled: toggleAlwaysOnTop(checked)
  - "Save Position":
      handleTriggered(): savePosition()
  - "Settings...":
      handleTriggered(): openSettings()
  addSeparator0()
  - "Quit":
      handleTriggered(): doQuit()
alwaysOnTopAction.setChecked(cfg.alwaysOnTop)

trayIcon.setContextMenu(trayMenu)
trayIcon.show()

win.setOnHamburgerClicked(proc(gx, gy: int) =
  trayMenu.popup(newQPoint(gx.cint, gy.cint))
)

restartRefreshTimer()
doRefresh()

discard app.exec()
