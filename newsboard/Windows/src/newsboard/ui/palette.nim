## The Windows brush set of the palette (glass look); the colours themselves are in themecolors.

import winsys
import ./gpu
import newsboard/ui/themecolors
export themecolors, winsys # systemUsesDark

proc brushColors*(palette: Palette): array[Brush, ColorF] =
  for brush, spec in brushSpecs(palette): result[brush] = rgbColor(spec.rgb, spec.alpha)

# the glass dialogs (glassui) follow the reader's theme choice
import glassui/palette as glassPalette

proc dialogPalette(): GlassPalette =
  let p = resolvePalette()
  GlassPalette(bg: p.bg, text: p.text, muted: p.muted, accent: p.accent, hot: p.hot, dark: p.dark, tintAlpha: p.tintAlpha)

setPaletteProvider(dialogPalette)
