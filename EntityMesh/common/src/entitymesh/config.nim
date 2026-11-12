## The data folder (Windows %APPDATA%\entitymesh, Linux ~/.local/share/entitymesh) holds {entitymesh.db, feeds.json,
## settings.json, feedstate.json, feeds.db (the Windows daemon's delivery), layout.bin}. ENTITYMESH_DATA moves the whole
## folder (tests, a second profile), ENTITYMESH_DB only the database.
import std/[json, os, strutils]
import entitymesh/secret          # per platform (Windows/src, Linux/src)

const AppName* = "entitymesh"

type
  FeedCfg* = object
    url*, name*: string
    enabled*: bool
  Settings* = object
    refreshMinutes*: int      ## fetch interval handed to the daemon / the own fetch cycle
    maxAgeDays*: int          ## articles older than this are neither fetched nor analysed
    useDaemon*: bool          ## "feedDaemon": "auto" (default) looks for the feeddaemon, "never" does not
    daemonRemote*: bool       ## "feedDaemon": "remote": an external feeddaemon over HTTP (daemonUrl + daemonToken)
    daemonUrl*: string        ## its base URL, e.g. http://host:8766
    daemonToken*: string      ## its bearer token (`feeddaemon token create entitymesh` on that machine)
    daemonInsecure*: bool     ## accept its self-signed TLS certificate
    glass*: bool              ## frosted-glass window (blur behind + translucent tint)
    glassAlpha*: float        ## opacity of the window surface 0.25 .. 1; < 0 = the theme's default
    theme*: int               ## 0 follows the system (automatic), 1 light, 2 dark
    seenUntil*: int64         ## when the window was last closed (unix time, 0 = never): what came later counts as new
    viewSaved*: bool          ## the keys below were found ("types" present); else the defaults of app.nim apply
    types*, rels*: seq[string] ## the entity types / relation kinds switched on (typeNames / relNames)
    listRise*: bool           ## the list is ordered by rise (A)

proc appDataHome(): string =
  ## Where the programs of this repository keep their data folders: %APPDATA% / $XDG_DATA_HOME.
  when defined(windows): getEnv("APPDATA")
  else: getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share")

proc dataDir*(): string =
  let env = getEnv("ENTITYMESH_DATA")
  if env.len > 0: env else: appDataHome() / AppName

proc dataFile*(name: string): string = dataDir() / name

proc dbPath*(): string =
  let env = getEnv("ENTITYMESH_DB")
  if env.len > 0: env else: dataFile("entitymesh.db")

proc matrixPath*(): string =
  ## EchoChamber's database, read as an additional source of articles. ENTITYMESH_MATRIX="" switches it off.
  if existsEnv("ENTITYMESH_MATRIX"): getEnv("ENTITYMESH_MATRIX")
  else: appDataHome() / "echochamber" / "matrix.db"

proc layoutPath*(): string = dbPath().changeFileExt("") & ".layout"

proc writeFileAtomic(path, content: string) =
  createDir(path.parentDir)
  let tmp = path & ".tmp"
  writeFile(tmp, content)
  when not defined(windows):
    setFilePermissions(tmp, {fpUserRead, fpUserWrite})        # settings.json holds the API key
  moveFile(tmp, path)

proc parseFeeds(path: string): seq[FeedCfg] =
  try:
    let root = parseJson(readFile(path))
    if root.kind == JObject and root.hasKey("feeds") and root["feeds"].kind == JArray:
      for feed in root["feeds"]:
        if feed.kind != JObject: continue
        let url = feed{"url"}.getStr()
        if url.len > 0:
          result.add FeedCfg(url: url, name: feed{"name"}.getStr(), enabled: feed{"enabled"}.getBool(true))
  except CatchableError: discard

proc saveFeeds*(feeds: seq[FeedCfg]) =
  var arr = newJArray()
  for feed in feeds: arr.add %*{"url": feed.url, "name": feed.name, "enabled": feed.enabled}
  try: writeFileAtomic(dataFile("feeds.json"), (%*{"feeds": arr}).pretty)
  except CatchableError: discard

const defaultFeeds = [
  ("https://www.tagesschau.de/index~rss2.xml", "Tagesschau"),
  ("https://www.spiegel.de/schlagzeilen/index.rss", "Spiegel"),
  ("https://www.heise.de/rss/heise-atom.xml", "heise"),
  ("https://feeds.bbci.co.uk/news/rss.xml", "BBC News"),
  ("https://www.theguardian.com/world/rss", "The Guardian"),
  ("https://feeds.npr.org/1001/rss.xml", "NPR"),
  ("https://www.aljazeera.com/xml/rss/all.xml", "Al Jazeera"),
  ("https://rss.dw.com/rdf/rss-en-all", "DW English")]

proc loadFeeds*(): seq[FeedCfg] =
  ## Own list; on the very first start it is copied from EchoChamber (same format), else a few defaults.
  let own = dataFile("feeds.json")
  if fileExists(own):
    result = parseFeeds(own)
    if result.len > 0: return
  let echo = appDataHome() / "echochamber" / "feeds.json"
  if not existsEnv("ENTITYMESH_DATA") and fileExists(echo): result = parseFeeds(echo)
  if result.len == 0:
    for (u, n) in defaultFeeds: result.add FeedCfg(url: u, name: n, enabled: true)
  saveFeeds(result)

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8766" -> "http://host:8766"; trailing slashes and a pasted "/rpc" are dropped. "" stays "".
  result = url.strip
  if result.len == 0: return
  if "://" notin result: result = "http://" & result
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  while result.endsWith("/"): result.setLen(result.len - 1)

proc loadSettings*(): Settings =
  result = Settings(refreshMinutes: 15, maxAgeDays: 30, useDaemon: getEnv("ENTITYMESH_FEEDDAEMON") != "never",
                    glass: true, glassAlpha: -1, theme: 0)
  try:
    let root = parseJson(readFile(dataFile("settings.json")))
    result.refreshMinutes = clamp(root{"refreshMinutes"}.getInt(result.refreshMinutes), 1, 1440)
    result.maxAgeDays = clamp(root{"maxAgeDays"}.getInt(result.maxAgeDays), 1, 60)
    case root{"feedDaemon"}.getStr()
    of "never": result.useDaemon = false
    of "remote":
      result.daemonUrl = normalizeDaemonUrl(root{"daemonUrl"}.getStr())
      result.daemonToken = root{"daemonToken"}.getStr().strip
      result.daemonInsecure = root{"daemonInsecure"}.getBool(false)
      result.daemonRemote = result.daemonUrl.len > 0 and result.useDaemon   # ENTITYMESH_FEEDDAEMON=never still wins
    else: discard
    result.glass = root{"glass"}.getBool(true)
    let glassAlpha = root{"glassAlpha"}.getFloat(-1)
    result.glassAlpha = if glassAlpha < 0: -1.0 else: clamp(glassAlpha, 0.25, 1.0)
    result.theme = case root{"theme"}.getStr()
                   of "light": 1
                   of "dark": 2
                   else: 0
    result.seenUntil = max(0'i64, int64(root{"seenUntil"}.getBiggestInt(0)))
    if root{"types"} != nil and root{"types"}.kind == JArray:
      result.viewSaved = true
      for entityType in root{"types"}: result.types.add entityType.getStr()
      if root{"relations"} != nil and root{"relations"}.kind == JArray:
        for relation in root{"relations"}: result.rels.add relation.getStr()
      result.listRise = root{"listOrder"}.getStr() == "rise"
    return
  except CatchableError: discard
  try:
    writeFileAtomic(dataFile("settings.json"), (%*{"refreshMinutes": result.refreshMinutes,
      "maxAgeDays": result.maxAgeDays, "feedDaemon": "auto"}).pretty)
  except CatchableError: discard

type
  AiCfg* = object
    ## Optional LLM used to rate entities / relations. The key lives under settings.json "ai" (Windows: encrypted with DPAPI).
    enabled*: bool
    provider*: string         ## "anthropic" | "openai" (any OpenAI-compatible endpoint) | "gemini" | "mistral"
    endpoint*, model*, apiKey*: string

const AiProviders* = ["anthropic", "openai", "gemini", "mistral"]

proc aiDefaultEndpoint*(provider: string): string =
  case provider
  of "openai": "https://api.openai.com/v1"
  of "gemini": "https://generativelanguage.googleapis.com"
  of "mistral": "https://api.mistral.ai/v1"
  else: "https://api.anthropic.com"

proc aiPricingUrl*(provider: string): string =
  case provider
  of "openai": "https://openai.com/api/pricing/"
  of "gemini": "https://ai.google.dev/gemini-api/docs/pricing"
  of "mistral": "https://docs.mistral.ai/inference/pricing"
  else: "https://www.anthropic.com/pricing"

proc aiDefaultModel*(provider: string): string =
  ## None: the list comes from the provider (Test connection in the settings), the user picks.
  ""

proc loadAi*(): AiCfg =
  result = AiCfg(provider: "anthropic", endpoint: aiDefaultEndpoint("anthropic"), model: "")
  try:
    let aiNode = parseJson(readFile(dataFile("settings.json"))){"ai"}
    if aiNode.isNil or aiNode.kind != JObject: return
    result.enabled = aiNode{"enabled"}.getBool(false)
    let provider = aiNode{"provider"}.getStr()
    if provider in AiProviders: result.provider = provider
    result.endpoint = aiNode{"endpoint"}.getStr(aiDefaultEndpoint(result.provider))
    result.model = aiNode{"model"}.getStr(aiDefaultModel(result.provider))
    result.apiKey = unprotect(aiNode{"key"}.getStr())
  except CatchableError: discard

proc saveAi*(config: AiCfg) =
  ## Writes only the "ai" key into settings.json, whatever else it holds.
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["ai"] = %*{"enabled": config.enabled, "provider": config.provider, "endpoint": config.endpoint, "model": config.model,
                  "key": protect(config.apiKey)}
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard

proc loadAiModels*(provider: string): seq[string] =
  ## The model list the last successful connection test fetched for this provider.
  try:
    let list = parseJson(readFile(dataFile("settings.json"))){"aiModels"}{provider}
    if not list.isNil and list.kind == JArray:
      for model in list: result.add model.getStr()
  except CatchableError: discard

proc saveAiModels*(provider: string, models: seq[string]) =
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  if root{"aiModels"}.isNil or root["aiModels"].kind != JObject: root["aiModels"] = newJObject()
  root["aiModels"][provider] = %models
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard

proc saveGlass*(glass: bool, alpha: float) =
  ## Writes only the glass keys into settings.json, whatever else it holds (and whoever wrote it).
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["glass"] = %glass
  root["glassAlpha"] = %(clamp(alpha, 0.25, 1.0))
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard

proc saveView*(types, rels: seq[string], rise: bool) =
  ## Writes only the view keys ("types", "relations", "listOrder") into settings.json, whatever else it holds.
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["types"] = %types
  root["relations"] = %rels
  root["listOrder"] = %(if rise: "rise" else: "rank")
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard

proc saveSeenUntil*(timestamp: int64) =
  ## Writes only the "seenUntil" key into settings.json, whatever else it holds.
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["seenUntil"] = %timestamp
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard

proc saveTheme*(mode: int) =
  ## Writes only the "theme" key into settings.json ("auto" / "light" / "dark"), whatever else it holds.
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["theme"] = %(case mode
                    of 1: "light"
                    of 2: "dark"
                    else: "auto")
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard
