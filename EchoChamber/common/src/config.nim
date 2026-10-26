## The data directory (Windows %APPDATA%\echochamber, Linux ~/.local/share/echochamber) holds
## {feeds.json, settings.json, matrix.db, feedstate.json}.
## Both JSON files are created with defaults on first start; reading is tolerant.
import std/[json, os, strutils, tables, math]
import feedcore/[atomicwrite, jsonfields]
import platform   # per platform (Windows/src, Linux/src)

const AppName* = "echochamber"

type
  FeedCfg* = object
    url*, name*: string
    enabled*: bool
  Settings* = object
    refreshMinutes*: int      ## fetch cycle interval
    maxAgeDays*: int          ## articles older than this are neither fetched nor shown
    useDaemon*: bool          ## "feedDaemon": "auto" (default) looks for the feeddaemon, "never" does not
    daemonRemote*: bool       ## "feedDaemon": "remote" connects to an external feeddaemon over HTTP (daemonUrl + daemonToken)
    daemonUrl*: string        ## base URL of the external daemon, e.g. http://host:8765
    daemonToken*: string      ## its bearer token (feeddaemon token create echochamber), stored in plain text
    daemonInsecure*: bool     ## accept a self-signed / mismatching TLS certificate of the external daemon
    glass*: bool              ## frosted-glass window (blur behind + translucent tint)
    glassAlpha*: float        ## opacity of the window surface 0.25 .. 1; < 0 = the theme's default

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8765" -> "http://host:8765"; trailing slashes (and a pasted "/rpc") are dropped. "" stays "".
  result = url.strip()
  if result.len == 0: return
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  if "://" notin result: result = "http://" & result

proc dataFile*(name: string): string =
  ## ECHOCHAMBER_DATA overrides the data directory (tests, a second profile).
  let dir = getEnv("ECHOCHAMBER_DATA")
  if dir.len > 0: dir / name else: appDataDir() / name

proc dataFolder*(): string = dataFile("x").parentDir

const defaultFeeds = [
  # German-language, spanning the editorial spectrum
  ("https://www.tagesschau.de/index~rss2.xml", "Tagesschau"),
  ("https://www.spiegel.de/schlagzeilen/index.rss", "Spiegel"),
  ("https://newsfeed.zeit.de/index", "Zeit"),
  ("https://rss.sueddeutsche.de/rss/Topthemen", "Süddeutsche"),
  ("https://www.faz.net/rss/aktuell/", "FAZ"),
  ("https://www.welt.de/feeds/latest.rss", "Welt"),
  ("https://taz.de/!p4608;rss/", "taz"),
  ("https://www.nzz.ch/recent.rss", "NZZ"),
  ("https://www.cicero.de/rss.xml", "Cicero"),
  ("https://www.heise.de/rss/heise-atom.xml", "heise"),
  # English-language
  ("https://feeds.bbci.co.uk/news/rss.xml", "BBC News"),
  ("https://www.theguardian.com/world/rss", "The Guardian"),
  ("https://moxie.foxnews.com/google-publisher/latest.xml", "Fox News"),
  ("https://feeds.npr.org/1001/rss.xml", "NPR"),
  ("https://www.aljazeera.com/xml/rss/all.xml", "Al Jazeera"),
  ("https://rss.dw.com/rdf/rss-en-all", "DW English"),
  ("https://www.nationalreview.com/feed/", "National Review"),
  ("https://jacobin.com/feed", "Jacobin")]

proc loadFeeds*(): seq[FeedCfg] =
  let path = dataFile("feeds.json")
  if fileExists(path):
    try:
      let root = parseJson(readFile(path))
      if root.kind == JObject and root.hasKey("feeds") and root["feeds"].kind == JArray:
        for feedEntry in root["feeds"]:
          if feedEntry.kind != JObject: continue
          var feed = FeedCfg(enabled: true)
          feedEntry.strField("url", feed.url); feedEntry.strField("name", feed.name); feedEntry.boolField("enabled", feed.enabled)
          if feed.url.len > 0: result.add feed
        return
    except CatchableError: discard
  # missing or unreadable: write the defaults
  var arr = newJArray()
  for (u, n) in defaultFeeds:
    result.add FeedCfg(url: u, name: n, enabled: true)
    arr.add %*{"url": u, "name": n, "enabled": true}
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(path, (%*{"feeds": arr}).pretty)
  except CatchableError: discard

proc saveFeeds*(feeds: seq[FeedCfg]) =
  ## Keeps feeds.json in step with the daemon's list (the cache that survives a mode switch).
  var arr = newJArray()
  for feed in feeds: arr.add %*{"url": feed.url, "name": feed.name, "enabled": feed.enabled}
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(dataFile("feeds.json"), (%*{"feeds": arr}).pretty)
  except CatchableError: discard

type
  AiSettings* = object
    provider*: string                   ## id from `aiProviders`; "off" = offline rules only
    keys*: Table[string, string]        ## provider id -> API token (stored in plain text in settings.json)
    picks*: Table[string, string]       ## provider id -> chosen model
  AiProvider* = object
    id*, label*, keyEnv*, note*: string ## keyEnv: environment variable used when no token is entered ("" = no token needed)
    modelsUrl*: string                  ## GET answers with the model list
    xApiKey*: bool                      ## token goes into an `x-api-key` header instead of `Authorization: Bearer`

let aiProviders* = @[
  AiProvider(id: "off", label: "Off (offline rules only)", note: "No network access, nothing leaves this PC."),
  AiProvider(id: "anthropic", label: "Anthropic (Claude)", keyEnv: "ANTHROPIC_API_KEY", xApiKey: true,
             modelsUrl: "https://api.anthropic.com/v1/models?limit=1000"),
  AiProvider(id: "openai", label: "OpenAI", keyEnv: "OPENAI_API_KEY", modelsUrl: "https://api.openai.com/v1/models"),
  AiProvider(id: "mistral", label: "Mistral", keyEnv: "MISTRAL_API_KEY", modelsUrl: "https://api.mistral.ai/v1/models"),
  AiProvider(id: "ollama", label: "Ollama (local)", note: "Talks to http://localhost:11434, no token needed.",
             modelsUrl: "http://localhost:11434/api/tags")]

proc effectiveToken*(provider: AiProvider, typed: string): string =
  ## The typed token, else the one from the provider's environment variable ("" = none; Ollama needs none).
  if typed.len > 0 or provider.keyEnv.len == 0: typed else: getEnv(provider.keyEnv)

proc providerIndex*(id: string): int =
  for i, provider in aiProviders:
    if provider.id == id: return i
  0

proc loadAi*(): AiSettings =
  result = AiSettings(provider: "off")
  let path = dataFile("settings.json")
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind == JObject and root.hasKey("ai") and root["ai"].kind == JObject:
      let j = root["ai"]
      j.strField("provider", result.provider)
      result.provider = aiProviders[providerIndex(result.provider)].id     # unknown id -> off
      var legacy = ""
      j.strField("model", legacy)                                          # older files: one model for the provider
      if legacy.len > 0: result.picks[result.provider] = legacy
      for (field, tbl) in [("keys", addr result.keys), ("models", addr result.picks)]:
        if j.hasKey(field) and j[field].kind == JObject:
          for k, value in j[field]:
            if value.kind == JString and value.str.len > 0: tbl[][k] = value.str
  except CatchableError: discard

proc saveAi*(aiSettings: AiSettings) =
  ## Writes only the "ai" object; every other key of settings.json stays as it is.
  var root = newJObject()
  let path = dataFile("settings.json")
  try:
    if fileExists(path):
      let j = parseJson(readFile(path))
      if j.kind == JObject: root = j
  except CatchableError: discard
  var keys = newJObject()
  for k, value in aiSettings.keys: keys[k] = %value
  var picks = newJObject()
  for k, value in aiSettings.picks: picks[k] = %value
  root["ai"] = %*{"provider": aiSettings.provider, "keys": keys, "models": picks}
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(path, root.pretty)
  except CatchableError: discard

proc loadSettings*(): Settings =
  result = Settings(refreshMinutes: 15, maxAgeDays: 14, useDaemon: true, glass: true, glassAlpha: -1)
  let path = dataFile("settings.json")
  if fileExists(path):
    try:
      let root = parseJson(readFile(path))
      if root.kind == JObject:
        root.intField("refreshMinutes", result.refreshMinutes, 1, 24 * 60)
        root.intField("maxAgeDays", result.maxAgeDays, 1, 365)
        var mode = "auto"
        root.strField("feedDaemon", mode)
        result.useDaemon = mode.toLowerAscii notin ["never", "remote"]
        result.daemonRemote = mode.toLowerAscii == "remote"
        var url = ""
        root.strField("daemonUrl", url)
        result.daemonUrl = normalizeDaemonUrl(url)
        root.strField("daemonToken", result.daemonToken)
        result.daemonToken = result.daemonToken.strip()
        root.boolField("daemonInsecure", result.daemonInsecure)
        root.boolField("glass", result.glass)
        let glassAlpha = root{"glassAlpha"}.getFloat(-1)
        result.glassAlpha = if glassAlpha < 0: -1.0 else: clamp(glassAlpha, 0.25, 1.0)
      return
    except CatchableError: return
  try:
    writeFileAtomic(path, (%*{"refreshMinutes": result.refreshMinutes, "maxAgeDays": result.maxAgeDays, "feedDaemon": "auto"}).pretty)
  except CatchableError: discard

proc saveDaemon*(useLocal, useRemote: bool, url, token: string, insecure: bool) =
  ## The FeedDaemon tab: writes only its keys, every other key of settings.json stays as it is. The address and token
  ## are kept even when the external daemon is switched off.
  var root = newJObject()
  let path = dataFile("settings.json")
  try:
    if fileExists(path):
      let j = parseJson(readFile(path))
      if j.kind == JObject: root = j
  except CatchableError: discard
  root["feedDaemon"] = %(if useRemote: "remote" elif useLocal: "auto" else: "never")
  root["daemonUrl"] = %url
  root["daemonToken"] = %token
  root["daemonInsecure"] = %insecure
  try:
    createDir(dataFile("x").parentDir)
    writeFileAtomic(path, root.pretty)
  except CatchableError: discard

proc saveGlass*(glass: bool, alpha: float) =
  ## Writes only the glass keys into settings.json, whatever else it holds (and whoever wrote it).
  var root = newJObject()
  try:
    let old = parseJson(readFile(dataFile("settings.json")))
    if old.kind == JObject: root = old
  except CatchableError: discard
  root["glass"] = %glass
  root["glassAlpha"] = %(round(clamp(alpha, 0.25, 1.0), 2))
  try: writeFileAtomic(dataFile("settings.json"), root.pretty)
  except CatchableError: discard
