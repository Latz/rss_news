## The colours of the current theme, and those made from an age or a name.
##
## Input:  the name of a theme (applyTheme), an age in seconds (ageHeat), a feed's name (feedColor).
## Output: the color... variables and activePalette set, false for an unknown theme; a colour.
import std/math
import reader2/settings
import gfx, win
import ../prefs/theme

static:   # theme.nim stays free of reader2 (SignalGrid imports it)
  for themeIndex, (name, _) in Palettes: doAssert name == Themes[themeIndex], "theme names differ from reader2's Themes: " & name

var                              # set by applyTheme
  activePalette*: Palette
  colorBackground*, colorPanel*, colorBar*, colorRow*, colorLine*, colorText*, colorBright*, colorDim*, colorDimmer*, colorAccent*, colorStripe*, colorHover*, colorSelected*, colorSelectedDim*: Color
  colorHot*, colorGood*, colorBad*, colorWarn*, colorStar*: Color

proc applyTheme*(name: string): bool =
  ## Sets the colours of theme `name`; false (nothing changed) for an unknown name. "auto" follows the desktop
  ## (light / dark and accent colour: win.systemTheme).
  ## Input:  name: the theme's name or "auto"
  ## Output: true: activePalette and the color... variables are set
  let (ok, themePalette) = palette(if name == AutoTheme: systemTheme() else: name)
  if not ok: return false
  activePalette = themePalette
  colorBackground = col(themePalette.bg); colorPanel = col(themePalette.panel); colorBar = col(themePalette.bar); colorRow = col(themePalette.row); colorLine = col(themePalette.line)
  colorText = col(themePalette.text); colorBright = col(themePalette.bright); colorDim = col(themePalette.dim); colorDimmer = col(themePalette.dimmer); colorAccent = col(themePalette.accent)
  colorStripe = col(themePalette.stripe); colorHover = col(themePalette.hover); colorSelected = col(themePalette.sel); colorSelectedDim = col(themePalette.selDim)
  colorHot = col(themePalette.hot); colorGood = col(themePalette.good); colorBad = col(themePalette.bad); colorWarn = col(themePalette.warn); colorStar = col(themePalette.star)
  true

discard applyTheme(Themes[0])

proc ageHeat*(age: int64): Color =
  ## The colour for a story's age, blended between the theme's six heat colours.
  ## Input:  age: seconds
  ## Output: the colour
  const stopAges = [0'i64, 900, 3600, 21600, 86400, 259200]
  let colorStops = [(stopAges[0], activePalette.heat[0]), (stopAges[1], activePalette.heat[1]), (stopAges[2], activePalette.heat[2]), (stopAges[3], activePalette.heat[3]), (stopAges[4], activePalette.heat[4]), (stopAges[5], activePalette.heat[5])]
  if age >= colorStops[^1][0]: return col(colorStops[^1][1])
  for stopIndex in 1 ..< colorStops.len:
    if age < colorStops[stopIndex][0]:
      let blend = float32(age - colorStops[stopIndex - 1][0]) / float32(colorStops[stopIndex][0] - colorStops[stopIndex - 1][0])
      return lerp(col(colorStops[stopIndex - 1][1]), col(colorStops[stopIndex][1]), blend)
  col(colorStops[^1][1])

proc feedColor*(name: string): Color =
  ## A stable colour per feed name (SignalGrid's hsl(hash, 0.55, 0.68); lightness 0.40 on a light theme).
  ## Input:  name: the feed's name
  ## Output: the colour
  var hash = 14695981039346656037'u64
  for character in name: hash = (hash xor character.uint64) * 1099511628211'u64
  let hue = float32(hash mod 360)
  let lightness = if activePalette.dark: 0.68'f32 else: 0.40'f32
  proc channel(offset: float32): float32 =
    ## One colour channel of the HSL colour.
    ## Input:  offset: 0 = red, 8 = green, 4 = blue
    ## Output: its value, 0 to 1
    let hueStep = (offset + hue / 30) mod 12
    lightness - 0.55 * min(lightness, 1 - lightness) * max(-1'f32, min(min(hueStep - 3, 9 - hueStep), 1'f32))
  Color(r: channel(0), g: channel(8), b: channel(4), a: 1)
