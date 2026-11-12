## Konfiguration (JSON unter %APPDATA%\MyzelReader\config.json, Linux: $XDG_DATA_HOME/myzel/config.json).
import std/[json, os]

type
  Config* = object
    ## Benutzerkonfiguration; fehlende Felder behalten ihre Standardwerte.
    pollIntervalMin*: int      ## Abstand der Feed-Abrufe in Minuten
    rotDays*: int              ## Tage ohne Nachfolger bis zur Verrottung
    simThreshold*: float       ## Kosinus-Schwelle fuer Kanten/Cluster
    windowHours*: int          ## Zeitfenster fuer Clustering
    feedDaemon*: string        ## "auto" (lokalen Daemon nutzen, wenn er laeuft), "remote" (externer) oder "never"
    daemonUrl*, daemonToken*: string  ## feedDaemon = "remote": Basis-URL und Bearer-Token des externen Daemons
    daemonInsecure*: bool      ## ... dessen nicht vertrauenswuerdiges TLS-Zertifikat akzeptieren
    glass*: bool               ## Milchglas-Fenster (Blur hinter dem Fenster plus transparente Toenung)
    glassAlpha*: float         ## Deckkraft der Fensterflaeche 0.25 .. 1

func defaultConfig*(): Config =
  Config(pollIntervalMin: 15, rotDays: 7, simThreshold: 0.30, windowHours: 72,
    feedDaemon: "auto", glass: true, glassAlpha: 0.72)

proc appDataDir*(): string =
  ## Datenverzeichnis der Anwendung (%APPDATA%\MyzelReader; Linux: $XDG_DATA_HOME/myzel, sonst ~/.local/share/myzel).
  when defined(windows): getEnv("APPDATA", getHomeDir()) / "MyzelReader"
  else: getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share") / "myzel"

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
    result.daemonUrl = j{"daemonUrl"}.getStr(result.daemonUrl)
    result.daemonToken = j{"daemonToken"}.getStr(result.daemonToken)
    result.daemonInsecure = j{"daemonInsecure"}.getBool(result.daemonInsecure)
    result.glass = j{"glass"}.getBool(result.glass)
    result.glassAlpha = clamp(j{"glassAlpha"}.getFloat(result.glassAlpha), 0.25, 1.0)
  except CatchableError:
    result = defaultConfig()
  result.pollIntervalMin = max(result.pollIntervalMin, 1)

proc saveConfigTo*(config: Config, path: string) =
  ## Schreibt die Konfiguration als JSON.
  createDir(parentDir(path))
  writeFile(path, pretty(%*{
    "pollIntervalMin": config.pollIntervalMin,
    "rotDays": config.rotDays,
    "simThreshold": config.simThreshold,
    "windowHours": config.windowHours,
    "feedDaemon": config.feedDaemon,
    "daemonUrl": config.daemonUrl,
    "daemonToken": config.daemonToken,
    "daemonInsecure": config.daemonInsecure,
    "glass": config.glass,
    "glassAlpha": config.glassAlpha}))

proc loadConfig*(): Config = loadConfigFrom(configPath())
proc saveConfig*(config: Config) = saveConfigTo(config, configPath())
