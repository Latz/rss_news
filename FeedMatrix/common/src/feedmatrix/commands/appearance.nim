## The look of the window: :font, :theme, :layout and :mouse.
##
## Input:  the arguments of the command, or the wanted mode or layout number.
## Output: the setting in the shared state and settings.json, applied at once; a status message, without a value the current one.
import std/strutils
from reader2/settings import Themes, Densities
import gfx
import ../cmdline/cmdline
from ../prefs/theme import AutoTheme
import ../state/state
import gettext_i18n

useDomain "feedmatrix"

proc fontCmd*(args: seq[string]) =
  ## :font [name] N
  ## Input:  args: words of the font's name and / or the size (8-40), either may be missing
  ## Output: the font set and saved, statusMessage
  var words = args
  if words.len > 0:
    try:
      fontPt = clamp(parseInt(words[^1]), 8, 40)
      words.setLen(words.len - 1)
    except ValueError: discard
  if words.len > 0: fontName = words.join(" ")
  applyFont()
  savePrefs()
  statusMessage = tr("font: $1", [gfxName() & " " & $fontPt]) & (if words.len > 0 and gfxName() != fontName: tr("  ($1 not found)", [fontName]) else: "")

proc setMouseMode*(on: bool) =
  ## Switches between mouse mode (button bars) and keyboard mode.
  ## Input:  on: true = mouse mode
  ## Output: mouseMode set and saved, statusMessage
  mouseMode = on
  hoverButton = -1
  savePrefs()
  statusMessage = if on: tr("mouse mode: buttons above and below  (F11 = keyboard mode)") else: tr("keyboard mode  (F11 = mouse mode)")

proc setLayout*(index: int) =
  ## Sets the row spacing.
  ## Input:  index: index into Densities
  ## Output: density and font set, saved, statusMessage
  density = index
  applyFont()
  savePrefs()
  statusMessage = "layout " & Densities[density] & "  (F9 = " & Densities[(density + 1) mod Densities.len] & ", :layout " & Densities.join("|") & ")"

proc themeCmd*(args: seq[string]) =
  ## :theme [name] sets the theme; without a name it shows the current one.
  ## Input:  args: the theme's name, may be empty
  ## Output: the theme set and saved, statusMessage
  if args.len == 0: statusMessage = "theme: " & themeName & "  (:theme " & Themes.join(" | ") & " | " & AutoTheme & ")"
  elif setTheme(args[0]):
    savePrefs()
    statusMessage = "theme " & themeName
  else: statusMessage = tr("unknown theme: $1", [args[0]]) & "  (" & Themes.join(" | ") & " | " & AutoTheme & ")"

proc mouseCmd*(args: seq[string]) =
  ## :mouse [on or off]; without a value it switches over.
  ## Input:  args: the value, may be empty
  ## Output: the mode set (setMouseMode)
  let switchValue = if args.len > 0: onOff(args[0]) else: -1
  setMouseMode(if switchValue < 0: not mouseMode else: switchValue == 1)

proc layoutCmd*(args: seq[string]) =
  ## :layout [name] sets the row spacing; without a known name it shows the current one.
  ## Input:  args: the name, may be empty
  ## Output: the spacing set (setLayout) or statusMessage
  let wanted = if args.len > 0: Densities.find(args[0].toLowerAscii) else: -1
  if wanted >= 0: setLayout(wanted)
  else: statusMessage = "layout: " & Densities[density] & "  (:layout " & Densities.join("|") & ")"
