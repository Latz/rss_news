## Configuration: feeds.json (feeds + categories) and settings.json (AI, refresh,
## window position). Both are plain JSON, loaded defensively (a missing or
## malformed file/field falls back to defaults, never raises) and written
## atomically. Files live in %APPDATA%\newsboard, except that a feeds.json
## sitting next to the exe wins (portable use).

import std/[json, os, strutils, sequtils, tables]
from std/unicode import toLower, runeLen, runeSubStr
import feedcore/[atomicwrite, appdata, jsonfields]
import ./model, ./i18n
when defined(windows): import winsys   # DPAPI for the API key and the daemon token

type
  FeedDef* = object
    url*, name*, category*: string
    enabled*: bool
    refreshMinutes*: int    # own polling interval in minutes (0 = the global one); own fetching only, the daemon keeps its schedule
    weight*: int            # -2..2: added to the ranking score of this feed's stories (0 = neutral)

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
    preferredCategories*: seq[string]  # reader's own category tabs: always shown first, favoured by the AI (+1 score)
    avoidedCategories*: seq[string]    # the opposite: stories there rank lower (-1 score), no tab priority
    excludedTerms*: seq[string]        # categories or title words that hide a story completely (and keep it from the AI)

  Settings* = object
    refreshMinutes*: int
    feedTimeoutSec*: int
    maxItemsPerFeed*: int
    minTeaserChars*: int    # drop items whose description is shorter (0 = off; headline-only feeds exist)
    heroMaxAgeHours*: int   # hero = most important article younger than this
    heroHoldHours*: int     # a chosen hero stays at least this long (0 = off) ...
    heroBreakScore*: int    # ... unless another story reaches this effective score (1..10)
    heroAgePenaltyPct*: int # hero choice: 1/100 rank point lost per hour beyond layout.FreshHours (25 = 0.25)
    subRows*: int           # compact rows below the hero (5..7)
    windowX*, windowY*, windowW*, windowH*: int
    alwaysOnTop*: bool
    theme*: string          # colour scheme: "auto" (follow Windows), "dark" or "light"
    language*: string       # interface language: "auto" (follow Windows) or a language code ("en", "de", "fr", "pt-BR" ...)
    windowOpacity*: int     # how opaque the main window's surface is, in percent (the rest is the blurred desktop)
    useDaemon*: bool        # "feedDaemon": "auto" (default) looks for the feeddaemon, "never" fetches on its own only
    daemonRemote*: bool     # "feedDaemon": "remote" connects to an external feeddaemon over HTTP (daemonUrl + daemonToken)
    daemonUrl*: string      # base URL of the external daemon, e.g. http://host:8765
    daemonInsecure*: bool   # accept a self-signed / mismatching TLS certificate of the external daemon
    userAgent*: string      # sent to every feed host
    proxy*: string          # "" = system default, else "host:port"
    parallelRequests*: int  # parallel fetch threads (1..16, feedcore's MaxFetchWorkers)
    daemonToken*: string    # its bearer token (feeddaemon token create newsboard); encrypted with DPAPI in settings.json on Windows (see saveSettings), like ai.apiKey
    ai*: AiSettings

  Tuning* = object          # the "Tuning" tab of the advanced settings: the knobs that shape the board
    heroMaxAgeHours*, heroHoldHours*, heroBreakScore*, heroAgePenaltyPct*, subRows*: int

  Network* = object         # the "Network & fetching" card of the System tab
    feedTimeoutSec*, parallelRequests*: int
    userAgent*, proxy*: string

  FeedsConfig* = object
    categories*: seq[string]
    feeds*: seq[FeedDef]

const MaxFeedWeight* = 2   # FeedDef.weight is -2..2
const DefaultUserAgent* = "Newsboard/1.0"   # App name/version sent as the User-Agent to every feed host
const AllTab* = "Alle"   # internal id of the first tab (what the reader sees is allTabLabel())

proc allTabLabel*(): string = tr("All")

proc displayCategory*(category: string): string =
  ## What the reader sees for a stored category: the fallback has a translated name, the AI's names stay.
  if category == FallbackCategory: tr("Other") else: category

proc dataDir*(): string = appDataDir("newsboard")
proc settingsFile*(): string = dataDir() / "settings.json"
proc feedsFile*(): string =
  let portable = getAppDir() / "feeds.json"
  if fileExists(portable): portable else: dataDir() / "feeds.json"

proc validLanguageSetting*(text: string): bool =
  ## "auto" or something shaped like a language code (2-3 letters, optionally "-" and a region/script of up to 8
  ## letters or digits). Whether such a language exists is decided at run time: an unknown code means "auto".
  if text == "auto": return true
  let parts = text.split('-')
  if parts.len < 1 or parts.len > 2: return false
  if parts[0].len < 2 or parts[0].len > 3 or not parts[0].allIt(it in {'a'..'z', 'A'..'Z'}): return false
  parts.len == 1 or (parts[1].len in 2..8 and parts[1].allIt(it in {'a'..'z', 'A'..'Z', '0'..'9'}))

proc normalizeCategories*(raw: seq[string]): seq[string] =
  ## The reader's preferred categories: single-line, trimmed, at most MaxCategoryChars, no empty or
  ## duplicate (case-insensitive) entries, not "Alle" / "Sonstiges" (reserved), at most MaxTabs.
  for name in raw:
    var clean = name.splitWhitespace().join(" ")
    if clean.len > MaxCategoryChars: clean = clean[0 ..< MaxCategoryChars].strip()
    if clean.len == 0 or sameCategory(clean, AllTab) or sameCategory(clean, "All") or
       sameCategory(clean, FallbackCategory) or sameCategory(clean, "Other"): continue
    if result.anyIt(sameCategory(it, clean)): continue
    result.add(clean)
    if result.len >= MaxTabs: break

proc feedCategory*(raw: seq[string]): string =
  ## The article's category without the AI: the first usable <category> the feed delivered, cleaned like the
  ## preferred ones; of a path ("Politik/Ausland", "News > Welt") only the top level. "" when none fits.
  var tops: seq[string]
  for name in raw: tops.add name.split({'/', '>', '|'})[0]
  let usable = normalizeCategories(tops)
  if usable.len > 0: usable[0] else: ""

proc normalizeTerms*(raw: seq[string]): seq[string] =
  ## The exclusion list (categories or title words): single-line, trimmed, at most MaxTermChars characters,
  ## no empty or duplicate (case-insensitive) entries, at most MaxExcludedTerms.
  for name in raw:
    var clean = name.splitWhitespace().join(" ")
    if clean.runeLen > MaxTermChars: clean = clean.runeSubStr(0, MaxTermChars).strip()
    if clean.len == 0 or result.anyIt(it.toLower() == clean.toLower()): continue
    result.add(clean)
    if result.len >= MaxExcludedTerms: break

const
  MinWindowOpacity* = 30       # percent: below this the text is hard to read on a busy desktop
  DefaultWindowOpacity* = 74

const DefaultExcludedTerms* = @["Sport", "Sports", "Fußball", "Soccer"]   # excluded until the reader changes the list (an empty list stays empty)

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8765" -> "http://host:8765"; trailing slashes (and a pasted "/rpc") are dropped. "" stays "".
  result = url.strip()
  if result.len == 0: return
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  if "://" notin result: result = "http://" & result

proc defaultSettings*(): Settings =
  Settings(refreshMinutes: 10, feedTimeoutSec: 15, userAgent: DefaultUserAgent, proxy: "", parallelRequests: 6, maxItemsPerFeed: 30, minTeaserChars: 0, heroMaxAgeHours: 24,
           heroHoldHours: 3, heroBreakScore: 10, heroAgePenaltyPct: 25,
           subRows: 6, windowX: 120, windowY: 120, windowW: 640, windowH: 480, alwaysOnTop: false,
           windowOpacity: DefaultWindowOpacity, theme: "auto", language: "auto", useDaemon: true,
           daemonRemote: false, daemonUrl: "", daemonToken: "", daemonInsecure: false,
           ai: AiSettings(enabled: true, baseUrl: "https://api.openai.com/v1", model: "gpt-4o-mini",
                          apiKey: "", maxBatch: 40, timeoutSec: 60, useClicks: true, reasoning: false, minScore: 0, maxAgeHours: 36, snippetChars: 200, embeddings: false,
                          embeddingModel: "text-embedding-3-small", clusterThreshold: 0.82, interests: "", preferredCategories: @[],
                          excludedTerms: DefaultExcludedTerms))

proc defaultFeeds*(): FeedsConfig =
  FeedsConfig(
    feeds: @[
      FeedDef(url: "https://www.tagesschau.de/infoservices/alle-meldungen-100~rss2.xml", name: "Tagesschau", category: "", enabled: true),
      FeedDef(url: "https://www.heise.de/rss/heise-atom.xml", name: "heise", category: "", enabled: true),
      FeedDef(url: "https://www.theguardian.com/environment/rss", name: "Guardian Umwelt", category: "", enabled: true),
      FeedDef(url: "https://www.deutschlandfunk.de/nachrichten-100.rss", name: "Deutschlandfunk", category: "", enabled: true),
      FeedDef(url: "https://www.spiegel.de/schlagzeilen/index.rss", name: "Spiegel", category: "", enabled: true),
      FeedDef(url: "https://newsfeed.zeit.de/index", name: "Zeit", category: "", enabled: true),
    ])

proc effectiveApiKey*(aiSettings: AiSettings): string =
  if aiSettings.apiKey.strip().len > 0: aiSettings.apiKey.strip() else: getEnv("OPENAI_API_KEY").strip()

proc aiAvailable*(aiSettings: AiSettings): bool =
  aiSettings.enabled and effectiveApiKey(aiSettings).len > 0

proc parseSettings*(text: string): Settings =
  ## Never raises; bad/missing fields keep their defaults.
  result = defaultSettings()
  try:
    let root = parseJson(text)
    if root.kind != JObject: return
    intField(root, "refreshMinutes", result.refreshMinutes, 1, 1440)
    intField(root, "feedTimeoutSec", result.feedTimeoutSec, 3, 120)
    strField(root, "userAgent", result.userAgent)
    result.userAgent = result.userAgent.strip()
    if result.userAgent.len == 0: result.userAgent = DefaultUserAgent
    strField(root, "proxy", result.proxy)
    result.proxy = result.proxy.strip()
    intField(root, "parallelRequests", result.parallelRequests, 1, 16)
    intField(root, "maxItemsPerFeed", result.maxItemsPerFeed, 5, 200)
    intField(root, "minTeaserChars", result.minTeaserChars, 0, 2000)
    intField(root, "heroMaxAgeHours", result.heroMaxAgeHours, 1, 24 * 14)
    intField(root, "heroHoldHours", result.heroHoldHours, 0, 24)
    intField(root, "heroBreakScore", result.heroBreakScore, 1, 10)
    intField(root, "heroAgePenaltyPct", result.heroAgePenaltyPct, 0, 100)
    intField(root, "subRows", result.subRows, 5, 7)
    intField(root, "windowX", result.windowX, -32000, 32000)
    intField(root, "windowY", result.windowY, -32000, 32000)
    intField(root, "windowW", result.windowW, 420, 4000)
    intField(root, "windowH", result.windowH, 320, 4000)
    boolField(root, "alwaysOnTop", result.alwaysOnTop)
    intField(root, "windowOpacity", result.windowOpacity, MinWindowOpacity, 100)
    var theme = result.theme
    strField(root, "theme", theme)
    if theme in ["auto", "dark", "light"]: result.theme = theme   # anything else: stay on "auto"
    var language = result.language
    strField(root, "language", language)
    if validLanguageSetting(language): result.language = language
    var feedDaemon = "auto"
    strField(root, "feedDaemon", feedDaemon)
    let daemonMode = feedDaemon.toLowerAscii()
    result.useDaemon = daemonMode notin ["never", "remote"]
    result.daemonRemote = daemonMode == "remote"
    var daemonUrl = result.daemonUrl
    strField(root, "daemonUrl", daemonUrl)
    result.daemonUrl = normalizeDaemonUrl(daemonUrl)
    strField(root, "daemonToken", result.daemonToken)
    boolField(root, "daemonInsecure", result.daemonInsecure)
    result.daemonToken = result.daemonToken.strip()
    if root.hasKey("ai") and root["ai"].kind == JObject:
      let aiNode = root["ai"]
      boolField(aiNode, "enabled", result.ai.enabled)
      strField(aiNode, "baseUrl", result.ai.baseUrl)
      strField(aiNode, "model", result.ai.model)
      strField(aiNode, "apiKey", result.ai.apiKey)
      intField(aiNode, "maxBatch", result.ai.maxBatch, 1, 100)
      intField(aiNode, "timeoutSec", result.ai.timeoutSec, 5, 300)
      strField(aiNode, "interests", result.ai.interests)
      proc categoryList(key: string): seq[string] =
        var raw: seq[string]
        if aiNode.hasKey(key) and aiNode[key].kind == JArray:
          for item in aiNode[key]:
            if item.kind == JString: raw.add(item.str)
        normalizeCategories(raw)
      result.ai.preferredCategories = categoryList("preferredCategories")
      result.ai.avoidedCategories = categoryList("avoidedCategories")
      if aiNode.hasKey("excludedTerms") and aiNode["excludedTerms"].kind == JArray:
        var raw: seq[string]
        for item in aiNode["excludedTerms"]:
          if item.kind == JString: raw.add(item.str)
        result.ai.excludedTerms = normalizeTerms(raw)
      boolField(aiNode, "useClicks", result.ai.useClicks)
      boolField(aiNode, "reasoning", result.ai.reasoning)
      intField(aiNode, "minScore", result.ai.minScore, 0, 10)
      intField(aiNode, "maxAgeHours", result.ai.maxAgeHours, 0, 720)
      intField(aiNode, "snippetChars", result.ai.snippetChars, 0, 800)
      boolField(aiNode, "embeddings", result.ai.embeddings)
      strField(aiNode, "embeddingModel", result.ai.embeddingModel)
      floatField(aiNode, "clusterThreshold", result.ai.clusterThreshold, 0.5, 0.99)
  except CatchableError:
    result = defaultSettings()

proc settingsToJson*(settings: Settings): JsonNode =
  %*{
    "refreshMinutes": settings.refreshMinutes, "feedTimeoutSec": settings.feedTimeoutSec,
    "userAgent": settings.userAgent, "proxy": settings.proxy, "parallelRequests": settings.parallelRequests,
    "maxItemsPerFeed": settings.maxItemsPerFeed, "minTeaserChars": settings.minTeaserChars, "heroMaxAgeHours": settings.heroMaxAgeHours,
    "heroHoldHours": settings.heroHoldHours, "heroBreakScore": settings.heroBreakScore,
    "heroAgePenaltyPct": settings.heroAgePenaltyPct,
    "subRows": settings.subRows, "windowX": settings.windowX, "windowY": settings.windowY,
    "windowW": settings.windowW, "windowH": settings.windowH, "alwaysOnTop": settings.alwaysOnTop,
    "windowOpacity": settings.windowOpacity, "theme": settings.theme, "language": settings.language,
    "feedDaemon": (if settings.daemonRemote: "remote" elif settings.useDaemon: "auto" else: "never"),
    "daemonUrl": settings.daemonUrl, "daemonToken": settings.daemonToken,
    "daemonInsecure": settings.daemonInsecure,
    "ai": {"enabled": settings.ai.enabled, "baseUrl": settings.ai.baseUrl, "model": settings.ai.model,
           "apiKey": settings.ai.apiKey, "maxBatch": settings.ai.maxBatch, "timeoutSec": settings.ai.timeoutSec,
           "interests": settings.ai.interests, "preferredCategories": settings.ai.preferredCategories, "avoidedCategories": settings.ai.avoidedCategories, "excludedTerms": settings.ai.excludedTerms,
           "useClicks": settings.ai.useClicks,
           "reasoning": settings.ai.reasoning, "minScore": settings.ai.minScore, "maxAgeHours": settings.ai.maxAgeHours, "snippetChars": settings.ai.snippetChars,
           "embeddings": settings.ai.embeddings, "embeddingModel": settings.ai.embeddingModel,
           "clusterThreshold": settings.ai.clusterThreshold}}

proc mapSecrets(root: JsonNode, transform: proc (text: string): string) =
  ## The two secrets of settings.json (daemonToken, ai.apiKey) go through `transform` in place.
  for node in [root, root{"ai"}]:
    if node == nil or node.kind != JObject: continue
    let key = if node == root: "daemonToken" else: "apiKey"
    if node{key} != nil and node{key}.kind == JString: node[key] = %transform(node{key}.getStr())

proc loadSettings*(path: string = settingsFile()): Settings =
  if fileExists(path):
    try:
      var text = readFile(path)
      when defined(windows):   # on Linux the file stays plain text
        let root = parseJson(text)
        mapSecrets(root, unprotectSecret)
        text = $root
      return parseSettings(text)
    except CatchableError: discard
  defaultSettings()

proc saveSettings*(settings: Settings, path: string = settingsFile()) =
  createDir(path.parentDir)
  let root = settingsToJson(settings)
  when defined(windows): mapSecrets(root, protectSecret)   # only encrypted for this Windows user lands on disk
  writeFileAtomic(path, root.pretty)

const OldDefaultCategories = [   # the first version's feeds.json gave its sample feeds these placeholder categories
  ("https://www.tagesschau.de/infoservices/alle-meldungen-100~rss2.xml", "Energie"),
  ("https://www.deutschlandfunk.de/nachrichten-100.rss", "Umwelt"),
  ("https://www.spiegel.de/schlagzeilen/index.rss", "Transit")]

proc isOldDefaultCategory*(url, category: string): bool =
  ## A sample feed still carrying the first version's placeholder category (general news filed as "Umwelt").
  (url, category) in OldDefaultCategories

proc parseFeeds*(text: string): FeedsConfig =
  ## Never raises. Returns defaults when the file yields no usable feed.
  result = FeedsConfig()
  try:
    let root = parseJson(text)
    if root.kind == JObject:
      if root.hasKey("categories") and root["categories"].kind == JArray:
        for category in root["categories"]:
          if category.kind == JString and category.str.strip().len > 0 and category.str.strip() notin result.categories:
            result.categories.add(category.str.strip())
      if root.hasKey("feeds") and root["feeds"].kind == JArray:
        for feedNode in root["feeds"]:
          if feedNode.kind != JObject or not feedNode.hasKey("url") or feedNode["url"].kind != JString: continue
          var feedDef = FeedDef(url: feedNode["url"].str.strip(), enabled: true)
          if feedDef.url.len == 0: continue
          strField(feedNode, "name", feedDef.name)
          strField(feedNode, "category", feedDef.category)
          if isOldDefaultCategory(feedDef.url, feedDef.category): feedDef.category = ""
          boolField(feedNode, "enabled", feedDef.enabled)
          intField(feedNode, "refreshMinutes", feedDef.refreshMinutes, 0, 1440)
          intField(feedNode, "weight", feedDef.weight, -MaxFeedWeight, MaxFeedWeight)
          result.feeds.add(feedDef)
          if feedDef.category.len > 0 and feedDef.category notin result.categories:
            result.categories.add(feedDef.category)
  except CatchableError:
    discard
  if result.feeds.len == 0: result = defaultFeeds()

proc feedBiasOf*(config: FeedsConfig): Table[string, int] =
  ## feed URL -> ranking bonus for the feeds with a weight (see FeedDef.weight).
  for feed in config.feeds:
    if feed.weight != 0: result[feed.url] = feed.weight

proc feedsToJson*(config: FeedsConfig): JsonNode =
  %*{"categories": config.categories,
     "feeds": config.feeds.mapIt(%*{"url": it.url, "name": it.name, "category": it.category, "enabled": it.enabled,
                           "refreshMinutes": it.refreshMinutes, "weight": it.weight})}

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

proc saveFeeds*(config: FeedsConfig, path: string = feedsFile()) =
  createDir(path.parentDir)
  writeFileAtomic(path, feedsToJson(config).pretty)

proc enabledUrls*(config: FeedsConfig): seq[string] =
  config.feeds.filterIt(it.enabled).mapIt(it.url)

proc feedFor*(config: FeedsConfig, url: string): FeedDef =
  for feed in config.feeds:
    if feed.url == url: return feed
  FeedDef(url: url, enabled: true)
