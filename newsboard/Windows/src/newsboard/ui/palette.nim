## The Windows brush set of the palette (glass look); the colours themselves are in themecolors.

import winsys
import ./gpu
import ui/themecolors
export themecolors, winsys # systemUsesDark

proc brushColors*(palette: Palette): array[Brush, ColorF] =
  for brush, spec in brushSpecs(palette): result[brush] = rgbColor(spec.rgb, spec.alpha)

# the glass dialogs (glassui) follow the reader's theme choice
import glassui/palette as glassPalette

proc dialogPalette(): GlassPalette =
  let currentPalette = resolvePalette()
  GlassPalette(bg: currentPalette.bg, text: currentPalette.text, muted: currentPalette.muted, accent: currentPalette.accent, hot: currentPalette.hot, dark: currentPalette.dark, tintAlpha: currentPalette.tintAlpha)

setPaletteProvider(dialogPalette)
