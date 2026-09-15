## Persistence for user settings and the "already seen this headline"
## history, as two separate JSON files under `getConfigDir()/midashigawa`:
## `config.json` (settings, window geometry) and `seen.json` (headline
## dedup keys plus when each was first seen, capped so it doesn't grow
## forever -- see saveSeenItems).

import std/[json, os, strutils, tables, times, algorithm, sets]
import ./model

type
  Config* = object
    feeds*: seq[string]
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
    windowOpacity*: float
    showAddedTime*: bool # append "(HH:mm)" -- the time each headline was
                         # first seen -- after its title in the ticker.
    alwaysOnTop*: bool
    windowX*: int
    windowY*: int
    screenName*: string # "" means windowX/Y are absolute desktop coordinates
                         # (old behavior / no screen matched yet); once set,
                         # windowX/Y are relative to that screen's origin.

proc defaultConfig*(): Config =
  Config(
    feeds: @["https://feeds.bbci.co.uk/news/rss.xml"],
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
    windowOpacity: 0.9,
    showAddedTime: true,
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
# TickerWidget.removeAfterSeconds/oldAfterSeconds in tickerwindow.nim,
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
          result.feeds.add(item.str)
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
    if node.hasKey("windowOpacity") and node["windowOpacity"].kind == JFloat:
      result.windowOpacity = node["windowOpacity"].getFloat()
    if node.hasKey("showAddedTime") and node["showAddedTime"].kind == JBool:
      result.showAddedTime = node["showAddedTime"].getBool()
    if node.hasKey("alwaysOnTop") and node["alwaysOnTop"].kind == JBool:
      result.alwaysOnTop = node["alwaysOnTop"].getBool()
    if node.hasKey("windowX") and node["windowX"].kind == JInt:
      result.windowX = node["windowX"].getInt()
    if node.hasKey("windowY") and node["windowY"].kind == JInt:
      result.windowY = node["windowY"].getInt()
    if node.hasKey("screenName") and node["screenName"].kind == JString:
      result.screenName = node["screenName"].str
  except CatchableError:
    result = defaultConfig()

proc saveConfig*(cfg: Config, path: string = configFile()) =
  ## Overwrites config.json wholesale with the current settings.
  createDir(path.parentDir)
  let node = %*{
    "feeds": cfg.feeds,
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
    "windowOpacity": cfg.windowOpacity,
    "showAddedTime": cfg.showAddedTime,
    "alwaysOnTop": cfg.alwaysOnTop,
    "windowX": cfg.windowX,
    "windowY": cfg.windowY,
    "screenName": cfg.screenName,
  }
  writeFile(path, node.pretty)

const MaxSeenKeys = 500 # caps the persisted file so it doesn't grow forever
                        # across months of refreshes; oldest-seen go first.

proc seenKeysFile*(): string =
  getConfigDir() / "midashigawa" / "seen.json"

proc loadSeenItems*(path: string = seenKeysFile()): OrderedTable[string, Time] =
  ## Never raises: a missing or malformed file just means "nothing seen
  ## before", same as a fresh install. Each key maps to the Time it was
  ## first seen -- what "old" is measured from (see model.nim's
  ## firstSeenTime). Also reads the older plain-array format (no
  ## timestamps, from before "old" was based on first-seen time rather
  ## than the feed's own publish date): those keys are migrated in as
  ## already-seen-at-the-epoch, so they read as old immediately rather
  ## than incorrectly looking brand new after an upgrade.
  result = initOrderedTable[string, Time]()
  if not fileExists(path):
    return
  try:
    let node = parseJson(readFile(path))
    case node.kind
    of JArray: # old format: plain list of keys, no timestamps
      for item in node:
        if item.kind == JString:
          result[item.str] = fromUnix(0)
    of JObject: # current format: key -> unix seconds first seen
      for key, val in node:
        if val.kind == JInt:
          result[key] = fromUnix(val.getInt())
    else:
      discard
  except CatchableError:
    result = initOrderedTable[string, Time]()

proc saveSeenItems*(items: OrderedTable[string, Time], path: string = seenKeysFile(),
                    keep: HashSet[string] = initHashSet[string]()) =
  ## Persists the "already seen" dedup keys with the time each was first
  ## seen. Keys in `keep` -- headlines still listed in some feed -- are always
  ## written: dropping one would make it look brand new after a restart. The
  ## rest is trimmed to the newest entries so the file stays within
  ## MaxSeenKeys rather than growing indefinitely.
  createDir(path.parentDir)
  var kept, others = newSeq[(string, Time)]()
  for key, time in items:
    if key in keep: kept.add((key, time))
    else: others.add((key, time))
  others.sort(proc(a, b: (string, Time)): int = cmp(b[1].toUnix(), a[1].toUnix())) # newest first
  let room = max(MaxSeenKeys - kept.len, 0)
  if others.len > room:
    others.setLen(room)
  var node = newJObject()
  for (key, time) in kept:
    node[key] = %(time.toUnix())
  for (key, time) in others:
    node[key] = %(time.toUnix())
  writeFile(path, node.pretty)

proc feedStateFile*(): string =
  getConfigDir() / "midashigawa" / "feedstate.json"

proc loadFeedStates*(path: string = feedStateFile()): Table[string, FeedState] =
  ## Never raises: a missing or malformed file just means every feed starts
  ## fresh (defaultFeedState: always due, no conditional headers, not
  ## disabled) -- same fail-open philosophy as loadSeenItems/loadConfig.
  ## Keyed by feed URL. Each field is read individually so a file from an
  ## older version (missing newer fields) or a hand-edited bad value still
  ## loads the rest.
  result = initTable[string, FeedState]()
  if not fileExists(path):
    return
  try:
    let node = parseJson(readFile(path))
    if node.kind != JObject:
      return
    for url, v in node:
      if v.kind != JObject:
        continue
      var st = defaultFeedState()
      if v.hasKey("etag") and v["etag"].kind == JString:
        st.etag = v["etag"].str
      if v.hasKey("lastModified") and v["lastModified"].kind == JString:
        st.lastModified = v["lastModified"].str
      if v.hasKey("lastCheckedAt") and v["lastCheckedAt"].kind == JInt:
        st.lastCheckedAt = fromUnix(v["lastCheckedAt"].getInt())
      if v.hasKey("lastSuccessAt") and v["lastSuccessAt"].kind == JInt:
        st.lastSuccessAt = fromUnix(v["lastSuccessAt"].getInt())
      if v.hasKey("consecutiveNoChangeCount") and v["consecutiveNoChangeCount"].kind == JInt:
        st.consecutiveNoChangeCount = v["consecutiveNoChangeCount"].getInt()
      if v.hasKey("consecutiveErrorCount") and v["consecutiveErrorCount"].kind == JInt:
        st.consecutiveErrorCount = v["consecutiveErrorCount"].getInt()
      if v.hasKey("consecutive404Count") and v["consecutive404Count"].kind == JInt:
        st.consecutive404Count = v["consecutive404Count"].getInt()
      if v.hasKey("nextEligibleCheck") and v["nextEligibleCheck"].kind == JInt:
        st.nextEligibleCheck = fromUnix(v["nextEligibleCheck"].getInt())
      if v.hasKey("disabled") and v["disabled"].kind == JBool:
        st.disabled = v["disabled"].getBool()
      if v.hasKey("lastStatus") and v["lastStatus"].kind == JInt:
        st.lastStatus = v["lastStatus"].getInt()
      result[url] = st
  except CatchableError:
    result = initTable[string, FeedState]()

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  createDir(path.parentDir)
  var node = newJObject()
  for url, st in states:
    node[url] = %*{
      "etag": st.etag,
      "lastModified": st.lastModified,
      "lastCheckedAt": st.lastCheckedAt.toUnix(),
      "lastSuccessAt": st.lastSuccessAt.toUnix(),
      "consecutiveNoChangeCount": st.consecutiveNoChangeCount,
      "consecutiveErrorCount": st.consecutiveErrorCount,
      "consecutive404Count": st.consecutive404Count,
      "nextEligibleCheck": st.nextEligibleCheck.toUnix(),
      "disabled": st.disabled,
      "lastStatus": st.lastStatus,
    }
  writeFile(path, node.pretty)

proc pruneFeedStates*(states: Table[string, FeedState], validUrls: seq[string]): Table[string, FeedState] =
  ## Drops entries for feed URLs no longer in Config.feeds, so removing a
  ## feed in Settings doesn't leave an orphaned etag/backoff entry behind
  ## forever in feedstate.json.
  let valid = validUrls.toHashSet()
  result = initTable[string, FeedState]()
  for url, st in states:
    if url in valid:
      result[url] = st
