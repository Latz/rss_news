## Konfiguration (JSON unter %APPDATA%\MyzelReader\config.json).
import std/[json, os]

type
  Config* = object
    ## Benutzerkonfiguration; fehlende Felder behalten ihre Standardwerte.
    pollIntervalMin*: int      ## Abstand der Feed-Abrufe in Minuten
    rotDays*: int              ## Tage ohne Nachfolger bis zur Verrottung
    simThreshold*: float       ## Kosinus-Schwelle fuer Kanten/Cluster
    windowHours*: int          ## Zeitfenster fuer Clustering
    feedDaemon*: string        ## "auto" (Daemon nutzen, wenn er laeuft) oder "never"

func defaultConfig*(): Config =
  Config(pollIntervalMin: 15, rotDays: 7, simThreshold: 0.30, windowHours: 72,
    feedDaemon: "auto")

proc appDataDir*(): string =
  ## Datenverzeichnis der Anwendung (%APPDATA%\MyzelReader).
  getEnv("APPDATA", getHomeDir()) / "MyzelReader"

proc dbPath*(): string = appDataDir() / "myzel.db"
proc configPath*(): string = appDataDir() / "config.json"

proc loadConfigFrom*(path: string): Config =
  ## Laedt die Konfiguration; bei fehlender/defekter Datei gelten die Defaults.
  result = defaultConfig()
  if not fileExists(path): return
  try:
    let j = parseJson(readFile(path))
    result.pollIntervalMin = j{"pollIntervalMin"}.getInt(result.pollIntervalMin)
    result.rotDays = j{"rotDays"}.getInt(result.rotDays)
    result.simThreshold = j{"simThreshold"}.getFloat(result.simThreshold)
    result.windowHours = j{"windowHours"}.getInt(result.windowHours)
    result.feedDaemon = j{"feedDaemon"}.getStr(result.feedDaemon)
  except CatchableError:
    result = defaultConfig()
  result.pollIntervalMin = max(result.pollIntervalMin, 1)

proc saveConfigTo*(c: Config, path: string) =
  ## Schreibt die Konfiguration als JSON.
  createDir(parentDir(path))
  writeFile(path, pretty(%*{
    "pollIntervalMin": c.pollIntervalMin,
    "rotDays": c.rotDays,
    "simThreshold": c.simThreshold,
    "windowHours": c.windowHours,
    "feedDaemon": c.feedDaemon}))

proc loadConfig*(): Config = loadConfigFrom(configPath())
proc saveConfig*(c: Config) = saveConfigTo(c, configPath())
