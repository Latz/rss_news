## Persistence for user settings, as `getConfigDir()/midashigawa/config.json`.
## The "already seen this headline" history and per-feed fetch/backoff state
## live in their own files -- see seenstore.nim and feedstatestore.nim.

import std/[json, os, strutils, sequtils]
import ./config/[seenstore, feedstatestore, atomicwrite]
import ./model

export seenstore, feedstatestore

type
  TimestampMode* = enum
    tmNone     ## no time next to headlines
    tmAdded    ## "(HH:mm)" the headline was first seen
    tmPublish  ## "(HH:mm)" the feed published it

  FeedConfig* = object
    url*: string
    customName*: string  # shown as the headline prefix instead of the feed's own title; "" = use that
    title*: string       # the feed's own channel title, learned from a fetch/test ("" = not known yet)
    enabled*: bool       # disabled feeds are neither fetched nor shown
    lastStatus*: string  # "Untested", "OK", "404 Not Found", ... (see the feed manager)

  ThemeKind* = enum
    tkSystem      ## follow the Windows light/dark app mode
    tkDarkMinimal ## fixed presets, see theme.nim
    tkPaperInk
    tkCyberpunk
    tkCustom      ## customBg/customText/customAccent

  Config* = object
    feeds*: seq[FeedConfig]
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

proc newFeed*(url: string, customName = ""): FeedConfig =
  FeedConfig(url: url, customName: customName, enabled: true, lastStatus: "Untested")

proc enabledUrls*(feeds: seq[FeedConfig]): seq[string] =
  for f in feeds:
    if f.enabled: result.add(f.url)

proc allUrls*(feeds: seq[FeedConfig]): seq[string] =
  for f in feeds: result.add(f.url)

proc displayName*(f: FeedConfig): string =
  ## What the feed list shows: the custom name, else the feed's own channel
  ## title, else the URL.
  if f.customName.len > 0: f.customName
  elif f.title.len > 0: f.title
  else: f.url

proc isFeedUrl*(s: string): bool =
  ## What the feed dialogs accept: an http(s) URL with something after the scheme.
  let l = s.strip().toLowerAscii()
  (l.startsWith("http://") and l.len > 7) or (l.startsWith("https://") and l.len > 8)

proc customNameFor*(feeds: seq[FeedConfig], url: string): string =
  for f in feeds:
    if f.url == url: return f.customName

proc withFeedNames*(feeds: seq[FeedConfig], results: seq[FeedResult]): seq[FeedResult] =
  ## A feed's custom name replaces its own title as the headline prefix.
  result = results
  for fr in result.mitems:
    let name = customNameFor(feeds, fr.url)
    if name.len > 0:
      for h in fr.items.mitems: h.feedTitle = name

proc learnFeedMeta*(feeds: var seq[FeedConfig], fetched, merged: seq[FeedResult]): bool =
  ## Records each feed's status ("OK" or the error text) from this cycle's
  ## fetch results and its own channel title from the merged (fetched or
  ## cached) items. True when anything changed and the config needs saving.
  for r in fetched:
    let status = if r.ok: "OK" else: r.error
    for f in feeds.mitems:
      if f.url == r.url and f.lastStatus != status:
        f.lastStatus = status
        result = true
  for fr in merged:
    if fr.items.len > 0 and fr.items[0].feedTitle.len > 0:
      for f in feeds.mitems:
        if f.url == fr.url and f.title != fr.items[0].feedTitle:
          f.title = fr.items[0].feedTitle
          result = true

proc fetchSetChanged*(a, b: seq[FeedConfig]): bool =
  ## Whether the list of *enabled* feed URLs differs (order matters: it is the
  ## ticker order) -- names and statuses don't need a refetch.
  enabledUrls(a) != enabledUrls(b)

proc feedNamesChanged*(a, b: seq[FeedConfig]): bool =
  for f in b:
    if customNameFor(a, f.url) != f.customName: return true

proc feedSummary*(feeds: seq[FeedConfig]): string =
  ## "5 feeds configured (4 active)"
  let n = feeds.len
  $n & (if n == 1: " feed" else: " feeds") & " configured (" & $enabledUrls(feeds).len & " active)"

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

proc loadConfig*(path: string = configFile()): Config =
  ## Never raises: falls back to defaults for a missing/malformed config
  ## file so the app always starts with something usable. Each field is
  ## read individually and only overwrites the default if present with the
  ## expected JSON type, so a config from an older version (missing newer
  ## fields) or a hand-edited file with one bad value still loads the rest.
  ## `path` defaults to the real config file; overridable so tests can
  ## round-trip through a temp file instead of touching the user's actual
  ## settings.
  result = defaultConfig()
  if not fileExists(path):
    return
  try:
    let node = parseJson(readFile(path))
    if node.hasKey("feeds") and node["feeds"].kind == JArray:
      result.feeds = @[]
      for item in node["feeds"]:
        if item.kind == JString and item.str.strip().len > 0:
          result.feeds.add(newFeed(item.str.strip()))   # older configs: a plain URL list
        elif item.kind == JObject and item.hasKey("url") and item["url"].kind == JString and
             item["url"].str.strip().len > 0:
          var f = newFeed(item["url"].str.strip())
          if item.hasKey("customName") and item["customName"].kind == JString:
            f.customName = item["customName"].str
          if item.hasKey("title") and item["title"].kind == JString:
            f.title = item["title"].str
          if item.hasKey("enabled") and item["enabled"].kind == JBool:
            f.enabled = item["enabled"].getBool()
          if item.hasKey("lastStatus") and item["lastStatus"].kind == JString:
            f.lastStatus = item["lastStatus"].str
          result.feeds.add(f)
    if node.hasKey("refreshIntervalMinutes") and node["refreshIntervalMinutes"].kind == JInt:
      result.refreshIntervalMinutes = node["refreshIntervalMinutes"].getInt()
    if node.hasKey("feedDisableAfterNotFoundCount") and node["feedDisableAfterNotFoundCount"].kind == JInt:
      result.feedDisableAfterNotFoundCount = node["feedDisableAfterNotFoundCount"].getInt()
    if node.hasKey("scrollSpeedPxPerSec") and node["scrollSpeedPxPerSec"].kind == JInt:
      result.scrollSpeedPxPerSec = node["scrollSpeedPxPerSec"].getInt()
    if node.hasKey("feedTimeoutSec") and node["feedTimeoutSec"].kind == JInt:
      result.feedTimeoutSec = node["feedTimeoutSec"].getInt()
    if node.hasKey("maxItemsPerFeed") and node["maxItemsPerFeed"].kind == JInt:
      result.maxItemsPerFeed = node["maxItemsPerFeed"].getInt()
    if node.hasKey("oldAfterDays") and node["oldAfterDays"].kind == JInt:
      result.oldAfterDays = node["oldAfterDays"].getInt()
    if node.hasKey("oldAfterHours") and node["oldAfterHours"].kind == JInt:
      result.oldAfterHours = node["oldAfterHours"].getInt()
    if node.hasKey("removeOldItems") and node["removeOldItems"].kind == JBool:
      result.removeOldItems = node["removeOldItems"].getBool()
    if node.hasKey("ageBasis") and node["ageBasis"].kind == JString and
       node["ageBasis"].str in ["added", "published"]:
      result.ageBasis = node["ageBasis"].str
    if node.hasKey("fontFamily") and node["fontFamily"].kind == JString:
      result.fontFamily = node["fontFamily"].str
    if node.hasKey("fontPointSize") and node["fontPointSize"].kind == JInt:
      result.fontPointSize = node["fontPointSize"].getInt()
    if node.hasKey("tickerWidth") and node["tickerWidth"].kind == JInt:
      result.tickerWidth = node["tickerWidth"].getInt()
    if node.hasKey("debugWidth") and node["debugWidth"].kind == JInt:
      result.debugWidth = node["debugWidth"].getInt()
    if node.hasKey("debugHeight") and node["debugHeight"].kind == JInt:
      result.debugHeight = node["debugHeight"].getInt()
    if node.hasKey("windowOpacity") and node["windowOpacity"].kind == JFloat:
      result.windowOpacity = node["windowOpacity"].getFloat()
    # older configs stored two bools instead of timestampMode
    if node.hasKey("showAddedTime") and node["showAddedTime"].kind == JBool and
       not node["showAddedTime"].getBool():
      result.timestampMode = tmNone
    elif node.hasKey("showPublishedTime") and node["showPublishedTime"].kind == JBool and
         node["showPublishedTime"].getBool():
      result.timestampMode = tmPublish
    if node.hasKey("timestampMode") and node["timestampMode"].kind == JString:
      case node["timestampMode"].str
      of "none":    result.timestampMode = tmNone
      of "added":   result.timestampMode = tmAdded
      of "publish": result.timestampMode = tmPublish
      else: discard
    if node.hasKey("themeKind") and node["themeKind"].kind == JString:
      case node["themeKind"].str
      of "system":      result.themeKind = tkSystem
      of "darkMinimal": result.themeKind = tkDarkMinimal
      of "paperInk":    result.themeKind = tkPaperInk
      of "cyberpunk":   result.themeKind = tkCyberpunk
      of "custom":      result.themeKind = tkCustom
      else: discard
    if node.hasKey("customBg") and node["customBg"].kind == JInt:
      result.customBg = node["customBg"].getInt() and 0xFFFFFF
    if node.hasKey("customText") and node["customText"].kind == JInt:
      result.customText = node["customText"].getInt() and 0xFFFFFF
    if node.hasKey("customAccent") and node["customAccent"].kind == JInt:
      result.customAccent = node["customAccent"].getInt() and 0xFFFFFF
    if node.hasKey("userAgent") and node["userAgent"].kind == JString:
      result.userAgent = node["userAgent"].str
    if node.hasKey("proxyServer") and node["proxyServer"].kind == JString:
      result.proxyServer = node["proxyServer"].str
    if node.hasKey("parallelRequests") and node["parallelRequests"].kind == JInt:
      result.parallelRequests = clamp(node["parallelRequests"].getInt(), 1, 16)
    if node.hasKey("maxFps") and node["maxFps"].kind == JInt:
      result.maxFps = node["maxFps"].getInt()
    if node.hasKey("pauseOnHover") and node["pauseOnHover"].kind == JBool:
      result.pauseOnHover = node["pauseOnHover"].getBool()
    if node.hasKey("pauseOnFullscreen") and node["pauseOnFullscreen"].kind == JBool:
      result.pauseOnFullscreen = node["pauseOnFullscreen"].getBool()
    if node.hasKey("autostart") and node["autostart"].kind == JBool:
      result.autostart = node["autostart"].getBool()
    if node.hasKey("alwaysOnTop") and node["alwaysOnTop"].kind == JBool:
      result.alwaysOnTop = node["alwaysOnTop"].getBool()
    if node.hasKey("windowX") and node["windowX"].kind == JInt:
      result.windowX = node["windowX"].getInt()
    if node.hasKey("windowY") and node["windowY"].kind == JInt:
      result.windowY = node["windowY"].getInt()
    if node.hasKey("screenName") and node["screenName"].kind == JString:
      result.screenName = node["screenName"].str
    sanitize(result)
  except CatchableError:
    result = defaultConfig()

proc saveConfig*(cfg: Config, path: string = configFile()) =
  ## Overwrites config.json wholesale with the current settings.
  createDir(path.parentDir)
  let node = %*{
    "feeds": cfg.feeds.mapIt(%*{"url": it.url, "customName": it.customName, "title": it.title,
                                "enabled": it.enabled, "lastStatus": it.lastStatus}),
    "refreshIntervalMinutes": cfg.refreshIntervalMinutes,
    "feedDisableAfterNotFoundCount": cfg.feedDisableAfterNotFoundCount,
    "scrollSpeedPxPerSec": cfg.scrollSpeedPxPerSec,
    "feedTimeoutSec": cfg.feedTimeoutSec,
    "maxItemsPerFeed": cfg.maxItemsPerFeed,
    "oldAfterDays": cfg.oldAfterDays,
    "oldAfterHours": cfg.oldAfterHours,
    "removeOldItems": cfg.removeOldItems,
    "ageBasis": cfg.ageBasis,
    "fontFamily": cfg.fontFamily,
    "fontPointSize": cfg.fontPointSize,
    "tickerWidth": cfg.tickerWidth,
    "debugWidth": cfg.debugWidth,
    "debugHeight": cfg.debugHeight,
    "windowOpacity": cfg.windowOpacity,
    "timestampMode": (case cfg.timestampMode
                      of tmNone: "none"
                      of tmAdded: "added"
                      of tmPublish: "publish"),
    "themeKind": (case cfg.themeKind
                  of tkSystem: "system"
                  of tkDarkMinimal: "darkMinimal"
                  of tkPaperInk: "paperInk"
                  of tkCyberpunk: "cyberpunk"
                  of tkCustom: "custom"),
    "customBg": cfg.customBg,
    "customText": cfg.customText,
    "customAccent": cfg.customAccent,
    "userAgent": cfg.userAgent,
    "proxyServer": cfg.proxyServer,
    "parallelRequests": cfg.parallelRequests,
    "maxFps": cfg.maxFps,
    "pauseOnHover": cfg.pauseOnHover,
    "pauseOnFullscreen": cfg.pauseOnFullscreen,
    "autostart": cfg.autostart,
    "alwaysOnTop": cfg.alwaysOnTop,
    "windowX": cfg.windowX,
    "windowY": cfg.windowY,
    "screenName": cfg.screenName,
  }
  writeFileAtomic(path, node.pretty)

proc isConfigFile*(path: string): bool =
  ## True when `path` is a readable JSON object with a "feeds" array -- the
  ## check before importing a config (loadConfig alone silently falls back to
  ## defaults for anything else).
  try:
    let node = parseJson(readFile(path))
    node.kind == JObject and node.hasKey("feeds") and node["feeds"].kind == JArray
  except CatchableError:
    false
