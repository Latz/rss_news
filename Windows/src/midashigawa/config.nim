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
    excludeTitles*: seq[string] # headlines containing any of these (case-insensitive) are hidden, this feed only
    highlightTitles*: seq[string] # headlines containing any of these (case-insensitive) are highlighted, this feed only
    refreshIntervalMinutes*: int # 0 = use Config.refreshIntervalMinutes; otherwise this feed's own polling cadence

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

proc newFeed*(url: string, customName = ""): FeedConfig =
  FeedConfig(url: url, customName: customName, enabled: true, lastStatus: "Untested")

proc enabledUrls*(feeds: seq[FeedConfig]): seq[string] =
  for feed in feeds:
    if feed.enabled: result.add(feed.url)

proc allUrls*(feeds: seq[FeedConfig]): seq[string] =
  for feed in feeds: result.add(feed.url)

proc displayName*(f: FeedConfig): string =
  ## What the feed list shows: the custom name, else the feed's own channel
  ## title, else the URL.
  if f.customName.len > 0: f.customName
  elif f.title.len > 0: f.title
  else: f.url

proc isFeedUrl*(s: string): bool =
  ## What the feed dialogs accept: an http(s) URL with something after the scheme.
  let lower = s.strip().toLowerAscii()
  (lower.startsWith("http://") and lower.len > 7) or (lower.startsWith("https://") and lower.len > 8)

proc normalizeFeedUrl*(s: string): string =
  ## A bare pasted domain ("example.com/feed") is as valid a paste as a full
  ## URL, so if there's no scheme at all, assume https:// rather than reject it.
  let trimmed = s.strip()
  if trimmed.len > 0 and not trimmed.toLowerAscii().startsWith("http://") and
     not trimmed.toLowerAscii().startsWith("https://"):
    "https://" & trimmed
  else:
    trimmed

proc customNameFor*(feeds: seq[FeedConfig], url: string): string =
  for feed in feeds:
    if feed.url == url: return feed.customName

proc withFeedNames*(feeds: seq[FeedConfig], results: seq[FeedResult]): seq[FeedResult] =
  ## A feed's custom name replaces its own title as the headline prefix.
  result = results
  for feedResult in result.mitems:
    let name = customNameFor(feeds, feedResult.url)
    if name.len > 0:
      for headline in feedResult.items.mitems: headline.feedTitle = name

proc parseKeywords*(s: string): seq[string] =
  ## Turns an edit box's raw text (comma- and/or newline-separated) into a
  ## clean keyword list: trimmed, empties dropped.
  for line in s.split('\n'):
    for piece in line.split(','):
      let keyword = piece.strip()
      if keyword.len > 0: result.add(keyword)

proc joinKeywords*(k: seq[string]): string =
  k.join(", ")

proc excludeTitlesFor*(feeds: seq[FeedConfig], url: string): seq[string] =
  for feed in feeds:
    if feed.url == url: return feed.excludeTitles

proc highlightTitlesFor*(feeds: seq[FeedConfig], url: string): seq[string] =
  for feed in feeds:
    if feed.url == url: return feed.highlightTitles

proc effectiveRefreshMinutes*(feed: FeedConfig, globalMinutes: int): int =
  ## A feed's own polling cadence, falling back to the app-wide default when
  ## it hasn't set one (refreshIntervalMinutes == 0).
  if feed.refreshIntervalMinutes > 0: feed.refreshIntervalMinutes else: globalMinutes

proc matchesKeyword*(title: string, patterns: seq[string], wholeWord = false): bool =
  let lower = title.toLowerAscii()
  for pattern in patterns:
    let needle = pattern.toLowerAscii()
    if needle.len == 0: continue
    if not wholeWord:
      if lower.contains(needle): return true
    else:
      var searchFrom = 0
      while true:
        let idx = lower.find(needle, searchFrom)
        if idx < 0: break
        let beforeOk = idx == 0 or not lower[idx - 1].isAlphaNumeric()
        let afterIdx = idx + needle.len
        let afterOk = afterIdx >= lower.len or not lower[afterIdx].isAlphaNumeric()
        if beforeOk and afterOk: return true
        searchFrom = idx + 1

proc filterExcluded*(feeds: seq[FeedConfig], globalFilters: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Drops items whose title matches a global or (that feed's) specific
  ## exclusion keyword, case-insensitive substring (or whole-word) match.
  result = results
  for feedResult in result.mitems:
    let patterns = globalFilters & excludeTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    feedResult.items = feedResult.items.filterIt(not matchesKeyword(it.title, patterns, wholeWord))

proc markHighlights*(feeds: seq[FeedConfig], globalKeywords: seq[string],
                      results: seq[FeedResult], wholeWord = false): seq[FeedResult] =
  ## Sets isHighlighted on items whose title matches a global or (that feed's)
  ## specific highlight keyword, case-insensitive substring (or whole-word) match.
  result = results
  for feedResult in result.mitems:
    let patterns = globalKeywords & highlightTitlesFor(feeds, feedResult.url)
    if patterns.len == 0: continue
    for headline in feedResult.items.mitems:
      headline.isHighlighted = matchesKeyword(headline.title, patterns, wholeWord)

proc learnFeedMeta*(feeds: var seq[FeedConfig], fetched, merged: seq[FeedResult]): bool =
  ## Records each feed's status ("OK" or the error text) from this cycle's
  ## fetch results and its own channel title from the merged (fetched or
  ## cached) items. True when anything changed and the config needs saving.
  for fetchResult in fetched:
    let status = if fetchResult.ok: "OK" else: fetchResult.error
    for feed in feeds.mitems:
      if feed.url == fetchResult.url and feed.lastStatus != status:
        feed.lastStatus = status
        result = true
  for feedResult in merged:
    if feedResult.items.len > 0 and feedResult.items[0].feedTitle.len > 0:
      for feed in feeds.mitems:
        if feed.url == feedResult.url and feed.title != feedResult.items[0].feedTitle:
          feed.title = feedResult.items[0].feedTitle
          result = true

proc fetchSetChanged*(a, b: seq[FeedConfig]): bool =
  ## Whether the list of *enabled* feed URLs differs (order matters: it is the
  ## ticker order) -- names and statuses don't need a refetch.
  enabledUrls(a) != enabledUrls(b)

proc feedNamesChanged*(a, b: seq[FeedConfig]): bool =
  ## Whether a display-only setting changed that needs a redisplay but not a
  ## refetch: custom name, exclude keywords, or highlight keywords.
  for feed in b:
    if customNameFor(a, feed.url) != feed.customName: return true
    if excludeTitlesFor(a, feed.url) != feed.excludeTitles: return true
    if highlightTitlesFor(a, feed.url) != feed.highlightTitles: return true

proc feedSummary*(feeds: seq[FeedConfig]): string =
  ## "5 feeds configured (4 active)"
  let count = feeds.len
  $count & (if count == 1: " feed" else: " feeds") & " configured (" & $enabledUrls(feeds).len & " active)"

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
          var feed = newFeed(item["url"].str.strip())
          if item.hasKey("customName") and item["customName"].kind == JString:
            feed.customName = item["customName"].str
          if item.hasKey("title") and item["title"].kind == JString:
            feed.title = item["title"].str
          if item.hasKey("enabled") and item["enabled"].kind == JBool:
            feed.enabled = item["enabled"].getBool()
          if item.hasKey("lastStatus") and item["lastStatus"].kind == JString:
            feed.lastStatus = item["lastStatus"].str
          if item.hasKey("excludeTitles") and item["excludeTitles"].kind == JArray:
            for keyword in item["excludeTitles"]:
              if keyword.kind == JString: feed.excludeTitles.add(keyword.str)
          if item.hasKey("highlightTitles") and item["highlightTitles"].kind == JArray:
            for keyword in item["highlightTitles"]:
              if keyword.kind == JString: feed.highlightTitles.add(keyword.str)
          if item.hasKey("refreshIntervalMinutes") and item["refreshIntervalMinutes"].kind == JInt:
            feed.refreshIntervalMinutes = max(0, item["refreshIntervalMinutes"].getInt())
          result.feeds.add(feed)
    if node.hasKey("globalFilters") and node["globalFilters"].kind == JArray:
      for keyword in node["globalFilters"]:
        if keyword.kind == JString: result.globalFilters.add(keyword.str)
    if node.hasKey("highlightKeywords") and node["highlightKeywords"].kind == JArray:
      for keyword in node["highlightKeywords"]:
        if keyword.kind == JString: result.highlightKeywords.add(keyword.str)
    if node.hasKey("wholeWordKeywords") and node["wholeWordKeywords"].kind == JBool:
      result.wholeWordKeywords = node["wholeWordKeywords"].getBool()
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
    if node.hasKey("customHighlight") and node["customHighlight"].kind == JInt:
      result.customHighlight = node["customHighlight"].getInt() and 0xFFFFFF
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
                                "enabled": it.enabled, "lastStatus": it.lastStatus,
                                "excludeTitles": it.excludeTitles, "highlightTitles": it.highlightTitles,
                                "refreshIntervalMinutes": it.refreshIntervalMinutes}),
    "globalFilters": cfg.globalFilters,
    "highlightKeywords": cfg.highlightKeywords,
    "wholeWordKeywords": cfg.wholeWordKeywords,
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
    "customHighlight": cfg.customHighlight,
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
