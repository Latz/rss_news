## Settings (JSON in %APPDATA%\ReleaseRadar\config.json). Missing fields keep their defaults.
import std/[json, os]

type
  Config* = object
    intervalMin*: int        ## minutes between fetches of the own cycle and the daemon's feed interval
    feedDaemon*: string      ## "never" (own fetch, default: the daemon keeps articles only 30-60 days and drops releases of
                             ## slow projects) or "auto" (use the local feed daemon when it runs)
    hotkeyMod*, hotkeyVk*: int  ## global hotkey that summons the drawer (MOD_* flags, virtual key); vk 0 = none
    keepDays*: int           ## seen releases older than this are pruned
    notify*: bool            ## balloon notification for new SECURITY / BREAKING releases

const
  ModAlt = 0x1
  ModControl = 0x2

func defaultConfig*(): Config =
  Config(intervalMin: 30, feedDaemon: "never", hotkeyMod: ModControl or ModAlt, hotkeyVk: 0x52,  # Ctrl+Alt+R
         keepDays: 120, notify: true)

proc appDataDir*(): string = getEnv("APPDATA", getHomeDir()) / "ReleaseRadar"
proc dbPath*(): string = appDataDir() / "releaseradar.db"
proc configPath*(): string = appDataDir() / "config.json"

proc loadConfigFrom*(path: string): Config =
  result = defaultConfig()
  if not fileExists(path): return
  try:
    let j = parseJson(readFile(path))
    result.intervalMin = j{"intervalMin"}.getInt(result.intervalMin)
    result.feedDaemon = j{"feedDaemon"}.getStr(result.feedDaemon)
    result.hotkeyMod = j{"hotkeyMod"}.getInt(result.hotkeyMod)
    result.hotkeyVk = j{"hotkeyVk"}.getInt(result.hotkeyVk)
    result.keepDays = j{"keepDays"}.getInt(result.keepDays)
    result.notify = j{"notify"}.getBool(result.notify)
  except CatchableError:
    result = defaultConfig()
  result.intervalMin = clamp(result.intervalMin, 1, 1440)
  result.keepDays = max(result.keepDays, 7)

proc saveConfigTo*(config: Config, path: string) =
  createDir(parentDir(path))
  writeFile(path, pretty(%*{
    "intervalMin": config.intervalMin, "feedDaemon": config.feedDaemon, "hotkeyMod": config.hotkeyMod,
    "hotkeyVk": config.hotkeyVk, "keepDays": config.keepDays, "notify": config.notify}))

proc loadConfig*(): Config = loadConfigFrom(configPath())
