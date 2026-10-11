## Reading/writing Config to config.json.

import std/[json, os, strutils, sequtils]
import ./configtype
import ./feedconfig
import feedcore/[atomicwrite, jsonfields]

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
          item.strField("customName", feed.customName)
          item.strField("title", feed.title)
          item.boolField("enabled", feed.enabled)
          item.strField("lastStatus", feed.lastStatus)
          item.strListField("excludeTitles", feed.excludeTitles)
          item.strListField("highlightTitles", feed.highlightTitles)
          item.intField("refreshIntervalMinutes", feed.refreshIntervalMinutes, lo = 0)
          item.intField("minItemsPerFeed", feed.minItemsPerFeed, lo = 0)
          result.feeds.add(feed)
    node.strListField("globalFilters", result.globalFilters)
    node.strListField("highlightKeywords", result.highlightKeywords)
    node.boolField("wholeWordKeywords", result.wholeWordKeywords)
    node.intField("refreshIntervalMinutes", result.refreshIntervalMinutes)
    node.intField("feedDisableAfterNotFoundCount", result.feedDisableAfterNotFoundCount)
    node.intField("scrollSpeedPxPerSec", result.scrollSpeedPxPerSec)
    node.intField("feedTimeoutSec", result.feedTimeoutSec)
    node.intField("maxItemsPerFeed", result.maxItemsPerFeed)
    node.intField("minItemsPerFeed", result.minItemsPerFeed)
    node.intField("oldAfterDays", result.oldAfterDays)
    node.intField("oldAfterHours", result.oldAfterHours)
    node.boolField("removeOldItems", result.removeOldItems)
    if node.hasKey("ageBasis") and node["ageBasis"].kind == JString and
       node["ageBasis"].str in ["added", "published"]:
      result.ageBasis = node["ageBasis"].str
    node.strField("fontFamily", result.fontFamily)
    node.intField("fontPointSize", result.fontPointSize)
    node.intField("tickerWidth", result.tickerWidth)
    node.intField("debugWidth", result.debugWidth)
    node.intField("debugHeight", result.debugHeight)
    node.intField("logX", result.logX)
    node.intField("logY", result.logY)
    node.intField("logWidth", result.logWidth)
    node.intField("logHeight", result.logHeight)
    node.floatField("windowOpacity", result.windowOpacity)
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
    for (key, dest) in [("customBg", addr result.customBg), ("customText", addr result.customText),
                        ("customAccent", addr result.customAccent), ("customHighlight", addr result.customHighlight)]:
      node.intField(key, dest[])
      dest[] = dest[] and 0xFFFFFF   # 0xRRGGBB
    node.strField("userAgent", result.userAgent)
    node.strField("proxyServer", result.proxyServer)
    node.intField("parallelRequests", result.parallelRequests, 1, 16)
    node.intField("maxFps", result.maxFps)
    node.boolField("pauseOnHover", result.pauseOnHover)
    node.boolField("pauseOnFullscreen", result.pauseOnFullscreen)
    node.boolField("autostart", result.autostart)
    var feedDaemon = "auto"
    node.strField("feedDaemon", feedDaemon)
    result.useDaemon = feedDaemon.toLowerAscii() != "never"
    node.boolField("alwaysOnTop", result.alwaysOnTop)
    node.strField("language", result.language)
    if result.language.strip().len == 0: result.language = "auto"
    node.intField("windowX", result.windowX)
    node.intField("windowY", result.windowY)
    node.strField("screenName", result.screenName)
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
    "logX": cfg.logX,
    "logY": cfg.logY,
    "logWidth": cfg.logWidth,
    "logHeight": cfg.logHeight,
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
    "feedDaemon": (if cfg.useDaemon: "auto" else: "never"),
    "alwaysOnTop": cfg.alwaysOnTop,
    "language": cfg.language,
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
