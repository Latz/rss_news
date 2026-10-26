## The Config type itself: its fields, sane defaults, the clamping applied to
## a hand-edited or imported file, and the small pure helpers that turn
## age-related settings into seconds. Loading/saving to disk lives in
## configio.nim.

import std/os
import ./feedconfig

type
  TimestampMode* = enum
    tmNone     ## no time next to headlines
    tmAdded    ## "(HH:mm)" the headline was first seen
    tmPublish  ## "(HH:mm)" the feed published it

  ThemeKind* = enum
    tkSystem      ## follow the Windows light/dark app mode
    tkDarkMinimal ## fixed presets, see theme.nim
    tkPaperInk
    tkCyberpunk
    tkSolarizedDark
    tkSolarizedLight
    tkNord
    tkDracula
    tkGruvbox
    tkCustom      ## customBg/customText/customAccent

  Config* = object
    ## All user settings; persisted as config.json (see configio.nim).
    feeds*: seq[FeedConfig]
    globalFilters*: seq[string] # headlines containing any of these (case-insensitive) are hidden, every feed
    highlightKeywords*: seq[string] # headlines containing any of these (case-insensitive) are highlighted, every feed
    wholeWordKeywords*: bool # exclude/highlight keywords match whole words only, not substrings ("art" won't match "cartoon")
    refreshIntervalMinutes*: int # default polling interval; a feed can override it
    feedDisableAfterNotFoundCount*: int # consecutive 404/410 responses before
                                        # a feed stops being actively polled
                                        # by the scheduled refresh (see
                                        # fetcher.nim/FeedState.disabled).
    scrollSpeedPxPerSec*: int
    feedTimeoutSec*: int # per-request network timeout
    maxItemsPerFeed*: int # newest N items kept per feed
    minItemsPerFeed*: int # a feed always keeps its newest N headlines, even past the remove-old age; 0 = off
    oldAfterDays*: int   # age threshold = days + hours ...
    oldAfterHours*: int
    removeOldItems*: bool # ... at which items are removed (true) or just dimmed (false)
    ageBasis*: string # "added" (default) or "published" -- what
                      # oldAfterDays/oldAfterHours measures age from. Any
                      # other/missing value falls back to "added", same as
                      # every other field here degrades on a bad config.
    fontFamily*: string   # "" = Segoe UI
    fontPointSize*: int
    tickerWidth*: int     # window width in px
    debugWidth*: int   # debug window's outer size; 0 = default
    debugHeight*: int
    windowOpacity*: float # 0.1 .. 1.0
    themeKind*: ThemeKind
    customBg*: int      # 0xRRGGBB, used when themeMode == thCustom
    customText*: int
    customAccent*: int
    customHighlight*: int # 0xRRGGBB, highlight-keyword color -- applies in every theme, not just Custom
    userAgent*: string  # "" -> the built-in default
    proxyServer*: string # "" -> the Windows default proxy; else "host:port"
    parallelRequests*: int # fetch worker threads (feeds of one host stay sequential)
    maxFps*: int        # 0 = display refresh rate
    pauseOnHover*: bool      # stop scrolling while the cursor is over a headline
    alertHoldSecs*: int      # a highlighted headline pauses this long at the reading position; 0 = off
    alertGlow*: bool         # thin accent glow around the ticker while a highlighted headline is held
    pauseOnFullscreen*: bool # stop scrolling while another app is fullscreen
    autostart*: bool    # mirrors the HKCU Run entry (see autostart.nim)
    timestampMode*: TimestampMode # which time, if any, follows each title
    alwaysOnTop*: bool
    windowX*: int       # window position (see screenName)
    windowY*: int
    screenName*: string # "" means windowX/Y are absolute desktop coordinates
                         # (old behavior / no screen matched yet); once set,
                         # windowX/Y are relative to that screen's origin.

proc defaultConfig*(): Config =
  ## Settings of a fresh install, also the fallback for a missing or unreadable file.
  Config(
    feeds: @[newFeed("https://feeds.bbci.co.uk/news/rss.xml")],
    refreshIntervalMinutes: 15,
    feedDisableAfterNotFoundCount: 8,
    scrollSpeedPxPerSec: 80,
    feedTimeoutSec: 10,
    maxItemsPerFeed: 10,
    minItemsPerFeed: 3,
    oldAfterDays: 0,
    oldAfterHours: 0,
    removeOldItems: false,
    ageBasis: "added",
    fontFamily: "",
    fontPointSize: 10,
    tickerWidth: 480,
    debugWidth: 0,
    debugHeight: 0,
    windowOpacity: 0.9,
    themeKind: tkSystem,
    # custom colours start as the Dark Minimal preset
    customBg: 0x1E1E1E,
    customText: 0xE0E0E0,
    customAccent: 0x0078D4,
    customHighlight: 0xFFC107,
    userAgent: "InfoDrift/1.0",
    proxyServer: "",
    parallelRequests: 4,
    maxFps: 0,
    pauseOnHover: true,
    alertHoldSecs: 8,
    alertGlow: true,
    pauseOnFullscreen: false,
    autostart: false,
    timestampMode: tmAdded,
    alwaysOnTop: true,
    windowX: 200,
    windowY: 200,
    screenName: "",
  )

proc configuredMaxAgeSeconds*(days, hours: int): int =
  ## The "mark item as old after" threshold from Settings, in seconds.
  days * 86400 + hours * 3600

# "Remove" mode auto-expires old items; "dim" mode leaves them in and just
# recolors them. Only one of the two is ever non-zero -- see
# gState.removeAfterSecs/oldAfterSeconds (tickerwindow/state.nim),
# which these feed.
proc removeAfterSeconds*(removeOldItems: bool, maxAgeSeconds: int): int =
  ## Age in seconds after which items are removed; 0 (never) when in dim mode.
  if removeOldItems: maxAgeSeconds else: 0

proc dimOldAfterSeconds*(removeOldItems: bool, maxAgeSeconds: int): int =
  ## Age in seconds after which items are dimmed; 0 (never) when in remove mode.
  if removeOldItems: 0 else: maxAgeSeconds

proc ageSettingsChanged*(before, after: Config): bool =
  ## Whether the age-related fields differ between two configs -- used to
  ## decide whether a settings save needs to trigger an immediate refresh
  ## (remove mode only filters at fetch time, so a threshold/basis change
  ## otherwise wouldn't take effect until the next scheduled refresh).
  before.ageBasis != after.ageBasis or before.removeOldItems != after.removeOldItems or
    before.oldAfterDays != after.oldAfterDays or before.oldAfterHours != after.oldAfterHours

proc migrateConfigDir*() =
  ## One-time migration from the old AppData folder names ("desktopticker", then "midashigawa"),
  ## so existing settings/seen/feedstate survive the app's renames.
  let newDir = getConfigDir() / "infodrift"
  for oldName in ["midashigawa", "desktopticker"]:
    let oldDir = getConfigDir() / oldName
    if dirExists(oldDir) and not dirExists(newDir):
      try:
        moveDir(oldDir, newDir)
      except OSError:
        discard

proc configFile*(): string =
  ## Location of config.json (in the per-user config directory).
  getConfigDir() / "infodrift" / "config.json"

proc sanitize*(cfg: var Config) =
  ## Clamps values a hand-edited or imported file could get wrong to what the
  ## settings dialogs allow: a zero refresh interval would refetch endlessly,
  ## a zero font size or width cannot be drawn.
  # lower bounds keep loops/timers sane; ranges mirror what the settings dialogs allow
  cfg.refreshIntervalMinutes = max(1, cfg.refreshIntervalMinutes)
  cfg.feedDisableAfterNotFoundCount = max(1, cfg.feedDisableAfterNotFoundCount)
  cfg.scrollSpeedPxPerSec = max(1, cfg.scrollSpeedPxPerSec)
  cfg.feedTimeoutSec = clamp(cfg.feedTimeoutSec, 1, 300)
  cfg.maxItemsPerFeed = max(1, cfg.maxItemsPerFeed)
  cfg.minItemsPerFeed = max(0, cfg.minItemsPerFeed)
  cfg.oldAfterDays = max(0, cfg.oldAfterDays)
  cfg.oldAfterHours = max(0, cfg.oldAfterHours)
  cfg.fontPointSize = clamp(cfg.fontPointSize, 6, 72)
  cfg.tickerWidth = clamp(cfg.tickerWidth, 100, 20000)
  cfg.debugWidth = max(0, cfg.debugWidth)
  cfg.debugHeight = max(0, cfg.debugHeight)
  cfg.windowOpacity = clamp(cfg.windowOpacity, 0.1, 1.0)
  cfg.parallelRequests = clamp(cfg.parallelRequests, 1, 16)
  cfg.maxFps = if cfg.maxFps <= 0: 0 else: clamp(cfg.maxFps, 10, 240)
