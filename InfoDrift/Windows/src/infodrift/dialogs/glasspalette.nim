## Hands the ticker's colour scheme to the glass dialogs (glassui): their palette follows the theme chosen in Settings,
## not only the Windows light/dark switch. `setGlassTheme` is called whenever the theme is applied.
## The dialogs must stay readable whatever theme is chosen, so the colours are moved to the WCAG minimums
## (BITV / BFIT-Bund "Kontraste"): text 7:1, small grey text 4.5:1, controls and their marks 3:1.

import ../../glassui/palette as glass
import ../theme

var gCurrent = glass.defaultPalette()

proc setGlassTheme*(palette: Palette) =
  ## Derives the glass palette from the ticker palette (muted = the dimmed-headline colour, hot = the highlight colour).
  let dark = luminance(palette.bg) < 128
  # the card veil lifts the surface a little (a lot on light); contrast has to hold against both it and the window
  let surface = blend(palette.bg, 0xFFFFFF, if dark: 7 else: 55)
  proc legible(color: int, ratio: float): int = ensureContrast(ensureContrast(color, palette.bg, ratio), surface, ratio)
  gCurrent = glass.GlassPalette(bg: palette.bg, text: legible(palette.text, 10.0), muted: legible(if dark: 0xD0D0D0 else: 0x3A3A3A, 7.0),   # neutral dark white, whatever tint the theme's dimmed colour has
                                
                                accent: legible(palette.accent, 3.0), hot: legible(palette.highlightColor, 3.0),
                                dark: dark, tintAlpha: 0.97)   # nearly opaque: the blurred desktop must not eat contrast

proc currentGlassPalette(): glass.GlassPalette = gCurrent

glass.setPaletteProvider(currentGlassPalette)
