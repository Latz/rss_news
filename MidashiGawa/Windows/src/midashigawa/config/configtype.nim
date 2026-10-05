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
    tkCustom      ## customBg/customText/customAccent

  Config* = object
    feeds*: seq[FeedConfig]
    globalFilters*: seq[string] # headlines containing any of these (case-insensitive) are hidden, every feed
    highlightKeywords*: seq[string] # headlines containing any of these (case-insensitive) are highlighted, every feed
    wholeWordKeywords*: bool # exclude/highlight keywords match whole words only, not substrings ("art" won't match "cartoon")
    refreshIntervalMinutes*: int
    feedDisableAfterNotFoundCount*: int # consecutive 404/410 responses before
                                        # a feed stops being actively polled
                                        # by the scheduled refresh (see
                                        # fetcher.nim/FeedState.disabled).
    scrollSpeedPxPerSec*: int
    feedTimeoutSec*: int
    maxItemsPerFeed*: int
    oldAfterDays*: int
    oldAfterHours*: int
    removeOldItems*: bool
    ageBasis*: string # "added" (default) or "published" -- what
                      # oldAfterDays/oldAfterHours measures age from. Any
                      # other/missing value falls back to "added", same as
                      # every other field here degrades on a bad config.
    fontFamily*: string
    fontPointSize*: int
    tickerWidth*: int
    debugWidth*: int   # debug window's outer size; 0 = default
    debugHeight*: int
    windowOpacity*: float
    themeKind*: ThemeKind
    customBg*: int      # 0xRRGGBB, used when themeMode == thCustom
    customText*: int
    customAccent*: int
    customHighlight*: int # 0xRRGGBB, highlight-keyword color -- applies in every theme, not just Custom
    userAgent*: string  # "" -> the built-in default
    proxyServer*: string # "" -> the Windows default proxy; else "host:port"
    parallelRequests*: int # fetch worker threads (feeds of one host stay sequential)
    maxFps*: int        # 0 = display refresh rate
    pauseOnHover*: bool
    pauseOnFullscreen*: bool
    autostart*: bool    # mirrors the HKCU Run entry (see autostart.nim)
    timestampMode*: TimestampMode # which time, if any, follows each title
    alwaysOnTop*: bool
    windowX*: int
    windowY*: int
    screenName*: string # "" means windowX/Y are absolute desktop coordinates
                         # (old behavior / no screen matched yet); once set,
                         # windowX/Y are relative to that screen's origin.

proc defaultConfig*(): Config =
  Config(
    feeds: @[newFeed("https://feeds.bbci.co.uk/news/rss.xml")],
    refreshIntervalMinutes: 15,
    feedDisableAfterNotFoundCount: 8,
    scrollSpeedPxPerSec: 80,
    feedTimeoutSec: 10,
    maxItemsPerFeed: 10,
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
    userAgent: "Midashigawa/1.0",
    proxyServer: "",
    parallelRequests: 4,
    maxFps: 0,
    pauseOnHover: true,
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
  if removeOldItems: maxAgeSeconds else: 0

proc dimOldAfterSeconds*(removeOldItems: bool, maxAgeSeconds: int): int =
  if removeOldItems: 0 else: maxAgeSeconds

proc ageSettingsChanged*(a, b: Config): bool =
  ## Whether the age-related fields differ between two configs -- used to
  ## decide whether a settings save needs to trigger an immediate refresh
  ## (remove mode only filters at fetch time, so a threshold/basis change
  ## otherwise wouldn't take effect until the next scheduled refresh).
  a.ageBasis != b.ageBasis or a.removeOldItems != b.removeOldItems or
    a.oldAfterDays != b.oldAfterDays or a.oldAfterHours != b.oldAfterHours

proc migrateConfigDir*() =
  ## One-time migration from the old "desktopticker" AppData folder name,
  ## so existing settings/seen/feedstate survive the app's rename.
  let oldDir = getConfigDir() / "desktopticker"
  let newDir = getConfigDir() / "midashigawa"
  if dirExists(oldDir) and not dirExists(newDir):
    try:
      moveDir(oldDir, newDir)
    except OSError:
      discard

proc configFile*(): string =
  getConfigDir() / "midashigawa" / "config.json"

proc sanitize*(cfg: var Config) =
  ## Clamps values a hand-edited or imported file could get wrong to what the
  ## settings dialogs allow: a zero refresh interval would refetch endlessly,
  ## a zero font size or width cannot be drawn.
  cfg.refreshIntervalMinutes = max(1, cfg.refreshIntervalMinutes)
  cfg.feedDisableAfterNotFoundCount = max(1, cfg.feedDisableAfterNotFoundCount)
  cfg.scrollSpeedPxPerSec = max(1, cfg.scrollSpeedPxPerSec)
  cfg.feedTimeoutSec = clamp(cfg.feedTimeoutSec, 1, 300)
  cfg.maxItemsPerFeed = max(1, cfg.maxItemsPerFeed)
  cfg.oldAfterDays = max(0, cfg.oldAfterDays)
  cfg.oldAfterHours = max(0, cfg.oldAfterHours)
  cfg.fontPointSize = clamp(cfg.fontPointSize, 6, 72)
  cfg.tickerWidth = clamp(cfg.tickerWidth, 100, 20000)
  cfg.debugWidth = max(0, cfg.debugWidth)
  cfg.debugHeight = max(0, cfg.debugHeight)
  cfg.windowOpacity = clamp(cfg.windowOpacity, 0.1, 1.0)
  cfg.parallelRequests = clamp(cfg.parallelRequests, 1, 16)
  cfg.maxFps = if cfg.maxFps <= 0: 0 else: clamp(cfg.maxFps, 10, 240)
