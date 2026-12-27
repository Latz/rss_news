## Theme "auto" of FeedMatrix: the palette (blue, violet, teal, grass, amber; -dark / -light) nearest to the desktop's
## colour scheme and accent colour (common/Linux/qtwayland/src/desktop.nim reads them from the portal).
##
## Input:  the desktop's accent colour and light / dark preference, and Qt's own guess.
## Output: the name of the accent, or of the whole palette (such as "teal-dark").
import desktop

const AccentHues = [("blue", 210.0), ("violet", 255.0), ("teal", 172.0), ("grass", 130.0), ("amber", 45.0)]   ## Radix accents

proc accentName*(accent: Accent): string =
  ## The FeedMatrix accent (blue, violet, teal, grass, amber) nearest to the desktop's; blue without one or for grey.
  ## Input:  accent: the desktop's accent colour
  ## Output: the name
  if not accent.known: return "blue"
  let top = max(accent.r, max(accent.g, accent.b))
  if top - min(accent.r, min(accent.g, accent.b)) < 0.08: return "blue"   # grey: no hue to follow
  let h = accent.hue
  var best = 1e9
  for (name, accentHue) in AccentHues:
    let distance = min(abs(h - accentHue), 360 - abs(h - accentHue))
    if distance < best: (best, result) = (distance, name)

proc themeFor*(look: Appearance, qtDark: bool): string =
  ## The palette name of theme "auto": the portal's colour scheme (Qt's guess when the portal has no preference).
  ## Input:  look: the portal's settings; qtDark: Qt's guess
  ## Output: the name
  accentName(look.accent) & (if look.prefersDark(qtDark): "-dark" else: "-light")

