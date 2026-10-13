## The Windows brush set of the palette (glass look); the colours themselves are in themecolors.

import winsys
import ./gpu
import newsboard/ui/themecolors
export themecolors, winsys # systemUsesDark

proc brushColors*(palette: Palette): array[Brush, ColorF] =
  for brush, spec in brushSpecs(palette): result[brush] = rgbColor(spec.rgb, spec.alpha)
