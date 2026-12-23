## The colours of a glass dialog. The default follows the Windows light/dark setting; a program with its own theme
## choice (Newsboard) installs a provider that returns its palette.
import winsys
export winsys.systemUsesDark

type
  GlassPalette* = object
    ## All 0xRRGGBB.
    bg*, text*, muted*, accent*, hot*: int
    dark*: bool
    tintAlpha*: float32   # opacity of the window surface (the rest is the blurred desktop)
    flat*: bool           # no glass: opaque, square corners, a frame in the accent colour

  PaletteProvider* = proc (): GlassPalette {.nimcall.}

proc defaultPalette*(): GlassPalette =
  if systemUsesDark():
    GlassPalette(bg: 0x14181E, text: 0xECEDEF, muted: 0x9298A2, accent: 0x5B9BFF, hot: 0xFFA552, dark: true,
                 tintAlpha: 0.74)
  else:
    GlassPalette(bg: 0xF3F5F9, text: 0x1E2025, muted: 0x636872, accent: 0x2F6FDE, hot: 0xD9480F, dark: false,
                 tintAlpha: 0.72)

var gProvider: PaletteProvider

proc setPaletteProvider*(provider: PaletteProvider) =
  ## nil = back to the system default.
  gProvider = provider

proc currentPalette*(): GlassPalette =
  if gProvider != nil: gProvider() else: defaultPalette()
