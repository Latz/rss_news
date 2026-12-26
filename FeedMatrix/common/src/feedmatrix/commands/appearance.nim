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
  mouseMode = on
  hoverButton = -1
  savePrefs()
  statusMessage = if on: tr("mouse mode: buttons above and below  (F11 = keyboard mode)") else: tr("keyboard mode  (F11 = mouse mode)")

proc setLayout*(index: int) =
  density = index
  applyFont()
  savePrefs()
  statusMessage = "layout " & Densities[density] & "  (F9 = " & Densities[(density + 1) mod Densities.len] & ", :layout " & Densities.join("|") & ")"

proc themeCmd*(args: seq[string]) =
  if args.len == 0: statusMessage = "theme: " & themeName & "  (:theme " & Themes.join(" | ") & " | " & AutoTheme & ")"
  elif setTheme(args[0]):
    savePrefs()
    statusMessage = "theme " & themeName
  else: statusMessage = tr("unknown theme: $1", [args[0]]) & "  (" & Themes.join(" | ") & " | " & AutoTheme & ")"

proc mouseCmd*(args: seq[string]) =
  let switchValue = if args.len > 0: onOff(args[0]) else: -1
  setMouseMode(if switchValue < 0: not mouseMode else: switchValue == 1)

proc layoutCmd*(args: seq[string]) =
  let wanted = if args.len > 0: Densities.find(args[0].toLowerAscii) else: -1
  if wanted >= 0: setLayout(wanted)
  else: statusMessage = "layout: " & Densities[density] & "  (:layout " & Densities.join("|") & ")"
