## Configuration: feeds.json (feeds + categories) and settings.json (AI, refresh,
## window position). Both are plain JSON, loaded defensively (a missing or
## malformed file/field falls back to defaults, never raises) and written
## atomically. Files live in %APPDATA%\newsboard, except that a feeds.json
## sitting next to the exe wins (portable use).

import std/[json, os, strutils, sequtils]
import ./atomicwrite

type
  FeedDef* = object
    url*, name*, category*: string
    enabled*: bool

  AiSettings* = object
    enabled*: bool
    baseUrl*: string    # OpenAI-compatible endpoint root; "/chat/completions" is appended
    model*: string
    apiKey*: string     # settings.json value; env OPENAI_API_KEY is used if this is empty
    maxBatch*: int      # max articles per request (token cost cap)
    timeoutSec*: int
    embeddings*: bool       # cluster by embedding similarity before the ranking LLM (extra cheap request)
    embeddingModel*: string
    clusterThreshold*: float  # cosine similarity from which two articles are one story
    snippetChars*: int      # teaser characters sent per article (0 = title only); 200 keeps tokens low
    maxAgeHours*: int       # articles older than this are never sent to the AI (0 = no limit)
    reasoning*: bool    # ask the AI for a one-sentence reason per score (more output tokens)
    minScore*: int      # hide rated articles below this score (0 = show everything)
    useClicks*: bool    # feed the reader's recent clicks into the prompt as interest hints
    interests*: string  # free text: topics the reader cares about, added to the AI prompt

  Settings* = object
    refreshMinutes*: int
    feedTimeoutSec*: int
    maxItemsPerFeed*: int
    minTeaserChars*: int    # drop items whose description is shorter (0 = off; headline-only feeds exist)
    heroMaxAgeHours*: int   # hero = most important article younger than this
    subRows*: int           # compact rows below the hero (5..7)
    windowX*, windowY*, windowW*, windowH*: int
    alwaysOnTop*: bool
    ai*: AiSettings

  FeedsConfig* = object
    categories*: seq[string]
    feeds*: seq[FeedDef]

const AllTab* = "Alle"

proc dataDir*(): string = getConfigDir() / "newsboard"
proc settingsFile*(): string = dataDir() / "settings.json"
proc feedsFile*(): string =
  let portable = getAppDir() / "feeds.json"
  if fileExists(portable): portable else: dataDir() / "feeds.json"

proc defaultSettings*(): Settings =
  Settings(refreshMinutes: 10, feedTimeoutSec: 15, maxItemsPerFeed: 30, minTeaserChars: 0, heroMaxAgeHours: 24,
           subRows: 6, windowX: 120, windowY: 120, windowW: 640, windowH: 480, alwaysOnTop: false,
           ai: AiSettings(enabled: true, baseUrl: "https://api.openai.com/v1", model: "gpt-4o-mini",
                          apiKey: "", maxBatch: 40, timeoutSec: 60, useClicks: true, reasoning: false, minScore: 0, maxAgeHours: 36, snippetChars: 200, embeddings: false,
                          embeddingModel: "text-embedding-3-small", clusterThreshold: 0.82, interests: ""))

proc defaultFeeds*(): FeedsConfig =
  FeedsConfig(
    categories: @["Energie", "Umwelt", "Transit"],
    feeds: @[
      FeedDef(url: "https://www.tagesschau.de/infoservices/alle-meldungen-100~rss2.xml", name: "Tagesschau", category: "Energie", enabled: true),
      FeedDef(url: "https://www.heise.de/rss/heise-atom.xml", name: "heise", category: "Energie", enabled: true),
      FeedDef(url: "https://www.theguardian.com/environment/rss", name: "Guardian Umwelt", category: "Umwelt", enabled: true),
      FeedDef(url: "https://www.deutschlandfunk.de/nachrichten-100.rss", name: "Deutschlandfunk", category: "Umwelt", enabled: true),
      FeedDef(url: "https://www.spiegel.de/schlagzeilen/index.rss", name: "Spiegel", category: "Transit", enabled: true),
      FeedDef(url: "https://newsfeed.zeit.de/index", name: "Zeit", category: "Transit", enabled: true),
    ])

proc effectiveApiKey*(ai: AiSettings): string =
  if ai.apiKey.strip().len > 0: ai.apiKey.strip() else: getEnv("OPENAI_API_KEY").strip()

proc aiAvailable*(ai: AiSettings): bool =
  ai.enabled and effectiveApiKey(ai).len > 0

proc intField(n: JsonNode, key: string, dest: var int, lo, hi: int) =
  if n.hasKey(key) and n[key].kind == JInt: dest = clamp(n[key].getInt(), lo, hi)

proc floatField(n: JsonNode, key: string, dest: var float, lo, hi: float) =
  if n.hasKey(key) and n[key].kind in {JFloat, JInt}: dest = clamp(n[key].getFloat(), lo, hi)

proc strField(n: JsonNode, key: string, dest: var string) =
  if n.hasKey(key) and n[key].kind == JString: dest = n[key].str

proc boolField(n: JsonNode, key: string, dest: var bool) =
  if n.hasKey(key) and n[key].kind == JBool: dest = n[key].getBool()

proc parseSettings*(text: string): Settings =
  ## Never raises; bad/missing fields keep their defaults.
  result = defaultSettings()
  try:
    let n = parseJson(text)
    if n.kind != JObject: return
    intField(n, "refreshMinutes", result.refreshMinutes, 1, 1440)
    intField(n, "feedTimeoutSec", result.feedTimeoutSec, 3, 120)
    intField(n, "maxItemsPerFeed", result.maxItemsPerFeed, 5, 200)
    intField(n, "minTeaserChars", result.minTeaserChars, 0, 2000)
    intField(n, "heroMaxAgeHours", result.heroMaxAgeHours, 1, 24 * 14)
    intField(n, "subRows", result.subRows, 5, 7)
    intField(n, "windowX", result.windowX, -32000, 32000)
    intField(n, "windowY", result.windowY, -32000, 32000)
    intField(n, "windowW", result.windowW, 420, 4000)
    intField(n, "windowH", result.windowH, 320, 4000)
    boolField(n, "alwaysOnTop", result.alwaysOnTop)
    if n.hasKey("ai") and n["ai"].kind == JObject:
      let a = n["ai"]
      boolField(a, "enabled", result.ai.enabled)
      strField(a, "baseUrl", result.ai.baseUrl)
      strField(a, "model", result.ai.model)
      strField(a, "apiKey", result.ai.apiKey)
      intField(a, "maxBatch", result.ai.maxBatch, 1, 100)
      intField(a, "timeoutSec", result.ai.timeoutSec, 5, 300)
      strField(a, "interests", result.ai.interests)
      boolField(a, "useClicks", result.ai.useClicks)
      boolField(a, "reasoning", result.ai.reasoning)
      intField(a, "minScore", result.ai.minScore, 0, 10)
      intField(a, "maxAgeHours", result.ai.maxAgeHours, 0, 720)
      intField(a, "snippetChars", result.ai.snippetChars, 0, 800)
      boolField(a, "embeddings", result.ai.embeddings)
      strField(a, "embeddingModel", result.ai.embeddingModel)
      floatField(a, "clusterThreshold", result.ai.clusterThreshold, 0.5, 0.99)
  except CatchableError:
    result = defaultSettings()

proc settingsToJson*(s: Settings): JsonNode =
  %*{
    "refreshMinutes": s.refreshMinutes, "feedTimeoutSec": s.feedTimeoutSec,
    "maxItemsPerFeed": s.maxItemsPerFeed, "minTeaserChars": s.minTeaserChars, "heroMaxAgeHours": s.heroMaxAgeHours,
    "subRows": s.subRows, "windowX": s.windowX, "windowY": s.windowY,
    "windowW": s.windowW, "windowH": s.windowH, "alwaysOnTop": s.alwaysOnTop,
    "ai": {"enabled": s.ai.enabled, "baseUrl": s.ai.baseUrl, "model": s.ai.model,
           "apiKey": s.ai.apiKey, "maxBatch": s.ai.maxBatch, "timeoutSec": s.ai.timeoutSec,
           "interests": s.ai.interests, "useClicks": s.ai.useClicks,
           "reasoning": s.ai.reasoning, "minScore": s.ai.minScore, "maxAgeHours": s.ai.maxAgeHours, "snippetChars": s.ai.snippetChars,
           "embeddings": s.ai.embeddings, "embeddingModel": s.ai.embeddingModel,
           "clusterThreshold": s.ai.clusterThreshold}}

proc loadSettings*(path: string = settingsFile()): Settings =
  if fileExists(path):
    try: return parseSettings(readFile(path))
    except CatchableError: discard
  defaultSettings()

proc saveSettings*(s: Settings, path: string = settingsFile()) =
  createDir(path.parentDir)
  writeFileAtomic(path, settingsToJson(s).pretty)

proc parseFeeds*(text: string): FeedsConfig =
  ## Never raises. Returns defaults when the file yields no usable feed.
  result = FeedsConfig()
  try:
    let n = parseJson(text)
    if n.kind == JObject:
      if n.hasKey("categories") and n["categories"].kind == JArray:
        for c in n["categories"]:
          if c.kind == JString and c.str.strip().len > 0 and c.str.strip() notin result.categories:
            result.categories.add(c.str.strip())
      if n.hasKey("feeds") and n["feeds"].kind == JArray:
        for f in n["feeds"]:
          if f.kind != JObject or not f.hasKey("url") or f["url"].kind != JString: continue
          var d = FeedDef(url: f["url"].str.strip(), enabled: true)
          if d.url.len == 0: continue
          strField(f, "name", d.name)
          strField(f, "category", d.category)
          boolField(f, "enabled", d.enabled)
          result.feeds.add(d)
          if d.category.len > 0 and d.category notin result.categories:
            result.categories.add(d.category)
  except CatchableError:
    discard
  if result.feeds.len == 0: result = defaultFeeds()

proc feedsToJson*(c: FeedsConfig): JsonNode =
  %*{"categories": c.categories,
     "feeds": c.feeds.mapIt(%*{"url": it.url, "name": it.name, "category": it.category, "enabled": it.enabled})}

proc loadFeeds*(path: string = feedsFile()): FeedsConfig =
  ## Writes the default feeds.json on first start so the user has something to edit.
  if fileExists(path):
    try: return parseFeeds(readFile(path))
    except CatchableError: discard
  result = defaultFeeds()
  try:
    createDir(path.parentDir)
    writeFileAtomic(path, feedsToJson(result).pretty)
  except CatchableError:
    discard

proc enabledUrls*(c: FeedsConfig): seq[string] =
  c.feeds.filterIt(it.enabled).mapIt(it.url)

proc feedFor*(c: FeedsConfig, url: string): FeedDef =
  for f in c.feeds:
    if f.url == url: return f
  FeedDef(url: url, enabled: true)
