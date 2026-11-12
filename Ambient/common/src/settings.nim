## The user's settings (glancenews.conf next to feeds.txt): intervals and theme. The feed list itself and the
## feeddaemon switch stay in feeds.txt, where the daemon link already reads them.
import std/[os, strutils]
import config

type
  ThemeMode* = enum tmSystem = "system", tmDark = "dark", tmLight = "light"

  Settings* = object
    rotateSec*: int       ## the headline changes every N seconds
    refreshMin*: int      ## the feeds are fetched every N minutes
    theme*: ThemeMode
    daemonUrl*: string    ## an external feeddaemon (e.g. http://host:8766); "" = the local one or the own fetching
    daemonToken*: string  ## its bearer token (`feeddaemon token create ambient` on that machine)
    daemonInsecure*: bool ## accept its self-signed TLS certificate

const
  MinRotateSec* = 5
  MaxRotateSec* = 600
  MinRefreshMin* = 1
  MaxRefreshMin* = 240
  DefaultSettings* = Settings(rotateSec: 30, refreshMin: 10, theme: tmSystem)

proc normalizeDaemonUrl*(url: string): string =
  ## "host:8766" -> "http://host:8766"; trailing slashes and a pasted "/rpc" are dropped. "" stays "".
  result = url.strip
  if result.len == 0: return
  if "://" notin result: result = "http://" & result
  while result.endsWith("/"): result.setLen(result.len - 1)
  if result.endsWith("/rpc"): result.setLen(result.len - 4)
  while result.endsWith("/"): result.setLen(result.len - 1)

proc clamped*(settings: Settings): Settings =
  result = settings
  result.rotateSec = clamp(settings.rotateSec, MinRotateSec, MaxRotateSec)
  result.refreshMin = clamp(settings.refreshMin, MinRefreshMin, MaxRefreshMin)
  result.daemonUrl = normalizeDaemonUrl(settings.daemonUrl)
  result.daemonToken = settings.daemonToken.strip

proc parseSettings*(text: string): Settings =
  ## "key = value" lines; unknown keys, comments and bad values keep the defaults.
  result = DefaultSettings
  for raw in text.splitLines:
    let line = raw.strip
    let separator = line.find('=')
    if line.len == 0 or line[0] == '#' or separator <= 0: continue
    let key = line[0 ..< separator].strip.toLowerAscii
    let raw = line[separator + 1 .. ^1].strip
    let value = raw.toLowerAscii
    try:
      case key
      of "rotate_seconds": result.rotateSec = parseInt(value)
      of "refresh_minutes": result.refreshMin = parseInt(value)
      of "theme":
        case value
        of "dark": result.theme = tmDark
        of "light": result.theme = tmLight
        of "system": result.theme = tmSystem
        else: discard
      of "daemon_url": result.daemonUrl = raw
      of "daemon_token": result.daemonToken = raw
      of "daemon_insecure": result.daemonInsecure = value in ["1", "true", "yes", "on"]
      else: discard
    except ValueError: discard
  result = result.clamped

proc serialize*(settings: Settings): string =
  let clamped = settings.clamped
  "# GlanceNews settings\nrotate_seconds = " & $clamped.rotateSec & "\nrefresh_minutes = " & $clamped.refreshMin &
    "\ntheme = " & $clamped.theme & "\n" &
    (if clamped.daemonUrl.len == 0: "" else:
      "daemon_url = " & clamped.daemonUrl & "\ndaemon_token = " & clamped.daemonToken &
      "\ndaemon_insecure = " & (if clamped.daemonInsecure: "true" else: "false") & "\n")

proc loadSettings*(): Settings =
  try: parseSettings(readFile(appDir() / "glancenews.conf"))
  except IOError: DefaultSettings

proc saveSettings*(settings: Settings) =
  let path = appDir() / "glancenews.conf"
  try:
    writeFile(path, serialize(settings))
    if settings.daemonToken.len > 0: setFilePermissions(path, {fpUserRead, fpUserWrite})   # the token
  except OSError, IOError: discard
