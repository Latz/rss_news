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

const
  MinRotateSec* = 5
  MaxRotateSec* = 600
  MinRefreshMin* = 1
  MaxRefreshMin* = 240
  DefaultSettings* = Settings(rotateSec: 30, refreshMin: 10, theme: tmSystem)

proc clamped*(settings: Settings): Settings =
  Settings(rotateSec: clamp(settings.rotateSec, MinRotateSec, MaxRotateSec),
           refreshMin: clamp(settings.refreshMin, MinRefreshMin, MaxRefreshMin), theme: settings.theme)

proc parseSettings*(text: string): Settings =
  ## "key = value" lines; unknown keys, comments and bad values keep the defaults.
  result = DefaultSettings
  for raw in text.splitLines:
    let line = raw.strip
    let separator = line.find('=')
    if line.len == 0 or line[0] == '#' or separator <= 0: continue
    let key = line[0 ..< separator].strip.toLowerAscii
    let value = line[separator + 1 .. ^1].strip.toLowerAscii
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
      else: discard
    except ValueError: discard
  result = result.clamped

proc serialize*(settings: Settings): string =
  let clamped = settings.clamped
  "# GlanceNews settings\nrotate_seconds = " & $clamped.rotateSec & "\nrefresh_minutes = " & $clamped.refreshMin &
    "\ntheme = " & $clamped.theme & "\n"

proc loadSettings*(): Settings =
  try: parseSettings(readFile(appDir() / "glancenews.conf"))
  except IOError: DefaultSettings

proc saveSettings*(settings: Settings) =
  try: writeFile(appDir() / "glancenews.conf", serialize(settings))
  except IOError: discard
