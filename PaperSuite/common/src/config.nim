## Settings (JSON in %APPDATA%\<app>\config.json; Linux: $XDG_DATA_HOME/<app>/config.json). Missing fields keep their defaults.
##
## "keywords", "categories" and "institutions" are objects term -> weight that are merged over the defaults of
## `defaultScoreConfig()`: a listed term replaces the default weight, weight 0 drops the term, others stay.
## Example: {"keywords": {"fuzzing": 6, "quantum": 0, "zero knowledge": 4}, "categories": {"cs.CR": 5}}
import std/[json, os, strutils]
import appinfo, engine/scorer

type
  Config* = object
    intervalMin*: int          ## minutes between fetches (own cycle and the daemon's feed interval)
    feedDaemon*: string        ## "auto" (use the local feed daemon when it runs) or "never"
    vaultDir*: string          ## "" = %USERPROFILE%\Documents\PaperVault
    autoDownload*: bool        ## fetch the PDF of every paper scoring at least `vaultThreshold`
    vaultThreshold*: float32
    minScore*: float32         ## the grid hides papers below this score
    halfLifeDays*: float32
    openAlexKey*: string       ## optional free OpenAlex API key (api_key=...): lifts the daily request limit
    theme*: string             ## "auto" (follow Windows), "light" or "dark"
    keepDays*: int             ## papers older than this are pruned unless their PDF is in the vault
    keywords*, categories*, institutions*: seq[Weighted]   ## user overrides, see above

func defaultConfig*(): Config =
  Config(intervalMin: 30, feedDaemon: "auto", autoDownload: true, vaultThreshold: 50, minScore: 0,
         halfLifeDays: 14, keepDays: 365, theme: "auto")

proc appDataDir*(): string =
  when defined(windows): getEnv("APPDATA", getHomeDir()) / appInfo().dataDirName
  else: getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share") / appInfo().dataDirName.toLowerAscii
proc dbPath*(): string = appDataDir() / appInfo().dbFileName
proc configPath*(): string = appDataDir() / "config.json"

proc readWeights(j: JsonNode, key: string): seq[Weighted] =
  let node = j{key}
  if node == nil or node.kind != JObject: return
  for term, w in node:
    if w.kind in {JInt, JFloat}: result.add (term, w.getFloat.float32)

func merged(base, user: seq[Weighted], lowerCase: bool): seq[Weighted] =
  ## `user` entries replace same-named `base` entries; weight 0 removes.
  result = base
  for (t, w) in user:
    let term = if lowerCase: t.toLowerAscii else: t
    var i = 0
    while i < result.len:
      if result[i].term == term: result.delete(i) else: inc i
    if w != 0: result.add (term, w)

proc loadConfigFrom*(path: string): Config =
  result = defaultConfig()
  if not fileExists(path): return
  try:
    let j = parseJson(readFile(path))
    result.intervalMin = j{"intervalMin"}.getInt(result.intervalMin)
    result.feedDaemon = j{"feedDaemon"}.getStr(result.feedDaemon)
    result.vaultDir = j{"vaultDir"}.getStr(result.vaultDir)
    result.autoDownload = j{"autoDownload"}.getBool(result.autoDownload)
    result.vaultThreshold = j{"vaultThreshold"}.getFloat(result.vaultThreshold.float).float32
    result.minScore = j{"minScore"}.getFloat(result.minScore.float).float32
    result.halfLifeDays = j{"halfLifeDays"}.getFloat(result.halfLifeDays.float).float32
    result.keepDays = j{"keepDays"}.getInt(result.keepDays)
    result.theme = j{"theme"}.getStr(result.theme)
    result.openAlexKey = j{"openAlexKey"}.getStr(result.openAlexKey)
    result.keywords = readWeights(j, "keywords")
    result.categories = readWeights(j, "categories")
    result.institutions = readWeights(j, "institutions")
  except CatchableError:
    result = defaultConfig()
  result.intervalMin = clamp(result.intervalMin, 1, 1440)
  result.keepDays = max(result.keepDays, 7)
  result.vaultThreshold = clamp(result.vaultThreshold, 0, 100)
  result.minScore = clamp(result.minScore, 0, 100)
  result.halfLifeDays = clamp(result.halfLifeDays, 1, 3650)

proc loadConfig*(): Config = loadConfigFrom(configPath())

proc saveSetting*(path, key: string, value: JsonNode) =
  ## Changes one key of config.json and keeps everything else the user wrote (a file that is not valid JSON is left alone).
  var j = newJObject()
  if fileExists(path):
    try: j = parseJson(readFile(path))
    except CatchableError: return
    if j.kind != JObject: return
  j[key] = value
  createDir(parentDir(path))
  writeFile(path, pretty(j) & chr(10))

func scoreConfig*(config: Config): ScoreConfig =
  ## The scorer's configuration: defaults with the user's weights merged in.
  result = defaultScoreConfig()
  result.keywords = merged(result.keywords, config.keywords, true)
  result.categories = merged(result.categories, config.categories, false)
  result.institutions = merged(result.institutions, config.institutions, true)
  result.halfLifeDays = config.halfLifeDays
  result.vaultThreshold = config.vaultThreshold
