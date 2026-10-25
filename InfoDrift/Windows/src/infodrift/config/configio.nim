## Reading/writing Config to config.json.

import std/[json, os, strutils, sequtils]
import ./configtype
import ./feedconfig
import ./atomicwrite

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
  if not fileExists(path):   # first run
    return
  try:
    # Pattern used for every field below: `if node has key and it has the right
    # JSON type: copy it`. Anything else keeps the default from defaultConfig().
    let node = parseJson(readFile(path))
    # feed list: either objects, or plain URL strings from older versions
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
          if item.hasKey("minItemsPerFeed") and item["minItemsPerFeed"].kind == JInt:
            feed.minItemsPerFeed = max(0, item["minItemsPerFeed"].getInt())
          result.feeds.add(feed)
    # keyword lists and matching mode
    if node.hasKey("globalFilters") and node["globalFilters"].kind == JArray:
      for keyword in node["globalFilters"]:
        if keyword.kind == JString: result.globalFilters.add(keyword.str)
    if node.hasKey("highlightKeywords") and node["highlightKeywords"].kind == JArray:
      for keyword in node["highlightKeywords"]:
        if keyword.kind == JString: result.highlightKeywords.add(keyword.str)
    if node.hasKey("wholeWordKeywords") and node["wholeWordKeywords"].kind == JBool:
      result.wholeWordKeywords = node["wholeWordKeywords"].getBool()
    # fetching and scrolling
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
    if node.hasKey("minItemsPerFeed") and node["minItemsPerFeed"].kind == JInt:
      result.minItemsPerFeed = node["minItemsPerFeed"].getInt()
    # old-item handling
    if node.hasKey("oldAfterDays") and node["oldAfterDays"].kind == JInt:
      result.oldAfterDays = node["oldAfterDays"].getInt()
    if node.hasKey("oldAfterHours") and node["oldAfterHours"].kind == JInt:
      result.oldAfterHours = node["oldAfterHours"].getInt()
    if node.hasKey("removeOldItems") and node["removeOldItems"].kind == JBool:
      result.removeOldItems = node["removeOldItems"].getBool()
    # only the two known values are accepted; anything else keeps the default "added"
    if node.hasKey("ageBasis") and node["ageBasis"].kind == JString and
       node["ageBasis"].str in ["added", "published"]:
      result.ageBasis = node["ageBasis"].str
    # appearance: font, size, opacity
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
    # theme by name; unknown names keep the current value
    if node.hasKey("themeKind") and node["themeKind"].kind == JString:
      case node["themeKind"].str
      of "system":      result.themeKind = tkSystem
      of "darkMinimal": result.themeKind = tkDarkMinimal
      of "paperInk":    result.themeKind = tkPaperInk
      of "cyberpunk":   result.themeKind = tkCyberpunk
      of "solarizedDark":  result.themeKind = tkSolarizedDark
      of "solarizedLight": result.themeKind = tkSolarizedLight
      of "nord":        result.themeKind = tkNord
      of "dracula":     result.themeKind = tkDracula
      of "gruvbox":     result.themeKind = tkGruvbox
      of "custom":      result.themeKind = tkCustom
      else: discard
    # colours are stored as 0xRRGGBB; mask off anything above 24 bits
    if node.hasKey("customBg") and node["customBg"].kind == JInt:
      result.customBg = node["customBg"].getInt() and 0xFFFFFF
    if node.hasKey("customText") and node["customText"].kind == JInt:
      result.customText = node["customText"].getInt() and 0xFFFFFF
    if node.hasKey("customAccent") and node["customAccent"].kind == JInt:
      result.customAccent = node["customAccent"].getInt() and 0xFFFFFF
    if node.hasKey("customHighlight") and node["customHighlight"].kind == JInt:
      result.customHighlight = node["customHighlight"].getInt() and 0xFFFFFF
    # network and performance
    if node.hasKey("userAgent") and node["userAgent"].kind == JString:
      result.userAgent = node["userAgent"].str
    if node.hasKey("proxyServer") and node["proxyServer"].kind == JString:
      result.proxyServer = node["proxyServer"].str
    if node.hasKey("parallelRequests") and node["parallelRequests"].kind == JInt:
      result.parallelRequests = clamp(node["parallelRequests"].getInt(), 1, 16)
    if node.hasKey("maxFps") and node["maxFps"].kind == JInt:
      result.maxFps = node["maxFps"].getInt()
    if node.hasKey("alertHoldSecs") and node["alertHoldSecs"].kind == JInt:
      result.alertHoldSecs = clamp(node["alertHoldSecs"].getInt(), 0, 60)
    if node.hasKey("alertGlow") and node["alertGlow"].kind == JBool:
      result.alertGlow = node["alertGlow"].getBool()
    if node.hasKey("pauseOnHover") and node["pauseOnHover"].kind == JBool:
      result.pauseOnHover = node["pauseOnHover"].getBool()
    if node.hasKey("pauseOnFullscreen") and node["pauseOnFullscreen"].kind == JBool:
      result.pauseOnFullscreen = node["pauseOnFullscreen"].getBool()
    # behaviour and window placement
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
    sanitize(result)   # clamp hand-edited values to sane ranges
  except CatchableError:   # malformed JSON: start over with the defaults
    result = defaultConfig()

proc saveConfig*(cfg: Config, path: string = configFile()) =
  ## Overwrites config.json wholesale with the current settings.
  createDir(path.parentDir)
  # keys must match those read in loadConfig; enums are stored by name, not by number
  let node = %*{
    "feeds": cfg.feeds.mapIt(%*{"url": it.url, "customName": it.customName, "title": it.title,
                                "enabled": it.enabled, "lastStatus": it.lastStatus,
                                "excludeTitles": it.excludeTitles, "highlightTitles": it.highlightTitles,
                                "refreshIntervalMinutes": it.refreshIntervalMinutes,
                                "minItemsPerFeed": it.minItemsPerFeed}),
    "globalFilters": cfg.globalFilters,
    "highlightKeywords": cfg.highlightKeywords,
    "wholeWordKeywords": cfg.wholeWordKeywords,
    "refreshIntervalMinutes": cfg.refreshIntervalMinutes,
    "feedDisableAfterNotFoundCount": cfg.feedDisableAfterNotFoundCount,
    "scrollSpeedPxPerSec": cfg.scrollSpeedPxPerSec,
    "feedTimeoutSec": cfg.feedTimeoutSec,
    "maxItemsPerFeed": cfg.maxItemsPerFeed,
    "minItemsPerFeed": cfg.minItemsPerFeed,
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
                  of tkSolarizedDark: "solarizedDark"
                  of tkSolarizedLight: "solarizedLight"
                  of tkNord: "nord"
                  of tkDracula: "dracula"
                  of tkGruvbox: "gruvbox"
                  of tkCustom: "custom"),
    "customBg": cfg.customBg,
    "customText": cfg.customText,
    "customAccent": cfg.customAccent,
    "customHighlight": cfg.customHighlight,
    "userAgent": cfg.userAgent,
    "proxyServer": cfg.proxyServer,
    "parallelRequests": cfg.parallelRequests,
    "maxFps": cfg.maxFps,
    "alertHoldSecs": cfg.alertHoldSecs,
    "alertGlow": cfg.alertGlow,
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
