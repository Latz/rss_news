## The desktop around a Qt program on Wayland, over D-Bus (dbus.nim); the app id comes from kwinbridge.setAppId:
## - xdg-desktop-portal Settings: light / dark and the accent colour (org.freedesktop.appearance), live with
##   SettingChanged.
## - the taskbar entry: com.canonical.Unity.LauncherEntry (Plasma's task manager shows the count as a badge and the
##   progress as a bar on the program's button; found through the desktop file <appId>.desktop).
## - one instance: the program owns the name <appId>; a second start hands its arguments and xdg-activation token
##   to the first (Activate) and exits.
import std/[math, os, strutils]
import dbus, kwinbridge

const
  PortalDest = "org.freedesktop.portal.Desktop"
  PortalPath = "/org/freedesktop/portal/desktop"
  PortalSettings = "org.freedesktop.portal.Settings"
  AppearanceNs = "org.freedesktop.appearance"
  LauncherIface = "com.canonical.Unity.LauncherEntry"

type
  Accent* = object
    known*: bool
    r*, g*, b*: float              ## 0..1
  Appearance* = object
    dark*: int                     ## 1 dark, 2 light, 0 no preference (portal color-scheme)
    accent*: Accent

# ---------------------------------------------------------------- theme
proc hue*(accent: Accent): float =
  ## Hue in degrees (0..360) of the accent colour.
  let (r, g, b) = (accent.r, accent.g, accent.b)
  let top = max(r, max(g, b))
  let bottom = min(r, min(g, b))
  let span = top - bottom
  if span <= 1e-6: return 0
  result = if top == r: 60 * (((g - b) / span) mod 6)
           elif top == g: 60 * ((b - r) / span + 2)
           else: 60 * ((r - g) / span + 4)
  if result < 0: result += 360

proc prefersDark*(look: Appearance, fallback: bool): bool =
  ## The portal's colour scheme; `fallback` (e.g. Qt's own guess) when it states no preference.
  if look.dark == 1: true elif look.dark == 2: false else: fallback

proc accentRgb*(accent: Accent): int =
  ## 0xRRGGBB of the accent colour, -1 without one.
  if not accent.known: return -1
  (int(round(accent.r * 255)) shl 16) or (int(round(accent.g * 255)) shl 8) or int(round(accent.b * 255))

proc applySetting(look: var Appearance, key: string, numbers: seq[float]) =
  case key
  of "color-scheme":
    if numbers.len >= 1: look.dark = int(numbers[^1])
  of "accent-color":
    if numbers.len >= 3:
      let (r, g, b) = (numbers[^3], numbers[^2], numbers[^1])
      look.accent = Accent(known: r in 0.0 .. 1.0 and g in 0.0 .. 1.0 and b in 0.0 .. 1.0, r: r, g: g, b: b)
  else: discard

proc readAppearance*(): Appearance =
  ## The portal's current values (ReadOne; the older Read for a portal before version 2).
  for key in ["color-scheme", "accent-color"]:
    var answer = call(PortalDest, PortalPath, PortalSettings, "ReadOne", [str AppearanceNs, str key], 1500)
    if not answer.ok: answer = call(PortalDest, PortalPath, PortalSettings, "Read", [str AppearanceNs, str key], 1500)
    if answer.ok: result.applySetting(key, answer.reply.numbers)

proc watchAppearance*(): bool =
  ## SettingChanged signals of the portal arrive through busTake (see appearanceChanged).
  watchSignal(PortalDest, PortalPath, PortalSettings, "SettingChanged")

proc appearanceChanged*(look: var Appearance, incoming: Incoming): bool =
  ## True if `incoming` changed light / dark or the accent colour.
  if not incoming.signal or incoming.member != "SettingChanged" or incoming.strings.len < 2: return false
  if incoming.strings[0] != AppearanceNs: return false
  let before = look
  look.applySetting(incoming.strings[1], incoming.numbers)
  look != before

# ---------------------------------------------------------------- taskbar
var
  shownCount = -1
  shownProgress = -1.0

proc appUri*(): string = "application://" & appId & ".desktop"

proc launcherProps*(count: int, progress: float): seq[(string, Arg)] =
  ## count < 0: no badge; progress < 0: no bar.
  @[("count", int64Arg(max(count, 0))), ("count-visible", boolArg(count > 0)),
    ("progress", doubleArg(clamp(progress, 0.0, 1.0))), ("progress-visible", boolArg(progress >= 0))]

proc setLauncher*(count: int, progress: float) =
  ## The badge (unread stories) and the bar (a refresh running); sent only when something changed.
  let rounded = if progress < 0: -1.0 else: round(progress * 50) / 50   # steps of 2 %: not a signal per story
  if count == shownCount and rounded == shownProgress: return
  if emit(objectPath & "/launcher", LauncherIface, "Update", [str appUri(), dict(launcherProps(count, rounded))]):
    (shownCount, shownProgress) = (count, rounded)

# ---------------------------------------------------------------- one instance
type Activation* = object
  token*: string                   ## xdg-activation token of the second start ("" = none)
  args*: seq[string]               ## its command line, file names made absolute

proc activationArgs*(token: string, args: seq[string]): seq[string] =
  ## Activate's array: the token first, then the arguments (relative paths resolved here, the first instance has
  ## another working directory).
  result = @[token]
  var i = 0
  while i < args.len:
    if args[i] == "--import-opml" and i + 1 < args.len:
      result.add args[i]
      result.add absolutePath(args[i + 1])
      inc i
    elif args[i].toLowerAscii.endsWith(".opml"): result.add absolutePath(args[i])   # opened from the file manager
    else: result.add args[i]
    inc i

proc opmlFiles*(args: seq[string]): seq[string] =
  ## The OPML files named on a command line: after --import-opml, or on their own (Exec=feedmatrix %f).
  var i = 0
  while i < args.len:
    if args[i] == "--import-opml" and i + 1 < args.len:
      result.add args[i + 1]
      inc i
    elif args[i].toLowerAscii.endsWith(".opml"): result.add args[i]
    inc i

proc parseActivation*(strings: seq[string]): Activation =
  if strings.len == 0: return
  Activation(token: strings[0], args: strings[1 .. ^1])

proc becomeSingle*(): bool =
  ## Owns <appId> and serves our object; false when another instance holds the name.
  if ownName(appId) != 0: return false
  discard serveObject(objectPath)
  true

proc handOver*(args: seq[string]): bool =
  ## A second start: the running instance gets our arguments and activation token. True if it took them.
  let token = getEnv("XDG_ACTIVATION_TOKEN")
  call(appId, objectPath, appId, "Activate", [strings(activationArgs(token, args))], 3000).ok
