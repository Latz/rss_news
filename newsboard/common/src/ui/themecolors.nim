## The window palette shared by the main window and the dialogs: the colours for the dark / light theme
## (the system's choice comes from platform.darkHook). The platform turns it into its own brush set.

import ../platform
import ./boardtypes
export boardtypes

type
  Palette* = object
    ## All 0xRRGGBB.
    bg*, text*, muted*, accent*, onAccent*, hot*: int
    dark*: bool
    tintAlpha*: float32   # opacity of the window surface (rest is the blurred desktop)

type ThemeMode* = enum
  tmAuto,    ## follow the system setting
  tmDark,
  tmLight

var gThemeMode*: ThemeMode   # the reader's choice (settings.theme); every palette (main window, new dialogs) follows it

proc themeModeOf*(name: string): ThemeMode =
  case name
  of "dark": tmDark
  of "light": tmLight
  else: tmAuto

proc themeName*(mode: ThemeMode): string =
  case mode
  of tmDark: "dark"
  of tmLight: "light"
  of tmAuto: "auto"

proc resolvePalette*(): Palette =
  result = if gThemeMode == tmDark or (gThemeMode == tmAuto and systemDark()):
    Palette(bg: 0x14181E, text: 0xECEDEF, muted: 0x9298A2, accent: 0x5B9BFF, onAccent: 0xFFFFFF,
            hot: 0xFFA552, dark: true, tintAlpha: 0.74)
  else:
    Palette(bg: 0xF3F5F9, text: 0x1E2025, muted: 0x636872, accent: 0x2F6FDE, onAccent: 0xFFFFFF,
            hot: 0xD9480F, dark: false, tintAlpha: 0.72)
  if gThemeMode == tmAuto:   # following the desktop: also its accent colour, where the platform knows one
    let accent = systemAccent()
    if accent >= 0: result.accent = accent

proc withOpacity*(palette: Palette, percent: int): Palette =
  ## The palette with the reader's window opacity (percent) as the surface alpha, instead of the theme's default.
  result = palette
  result.tintAlpha = clamp(percent, 30, 100).float32 / 100


proc brushSpecs*(palette: Palette): array[Brush, BrushSpec] =
  ## The colour of every brush role. Dark: white glass on a dark tint, light rim. Light: bright milky glass,
  ## darker rim. The legacy ticker roles (brHamBg/brHamIcon/brLoad) are kept filled but unused.
  const white = 0xFFFFFF
  const black = 0x000000
  if palette.dark:
    [brNew: (palette.onAccent, 1'f32), brOld: (palette.muted, 1'f32), brNormal: (palette.text, 1'f32), brAccent: (palette.accent, 1'f32),
     brHamBg: (white, 0.12'f32), brHamIcon: (white, 0.15'f32), brLoad: (palette.bg, 1'f32), brHighlight: (palette.hot, 1'f32),
     brTint: (palette.bg, palette.tintAlpha), brGlass: (white, 0.07'f32), brGlassHover: (white, 0.13'f32),
     brGlassBorder: (white, 0.15'f32), brSpecular: (white, 0.30'f32), brShadow: (black, 0.10'f32),
     brAccentSoft: (palette.accent, 0.32'f32), brSkeleton: (white, 0.09'f32), brIconDim: (palette.muted, 0.6'f32),
     brPanel: (palette.bg, 0.94'f32)]
  else:
    [brNew: (palette.onAccent, 1'f32), brOld: (palette.muted, 1'f32), brNormal: (palette.text, 1'f32), brAccent: (palette.accent, 1'f32),
     brHamBg: (white, 0.8'f32), brHamIcon: (black, 0.10'f32), brLoad: (palette.bg, 1'f32), brHighlight: (palette.hot, 1'f32),
     brTint: (palette.bg, palette.tintAlpha), brGlass: (white, 0.55'f32), brGlassHover: (white, 0.85'f32),
     brGlassBorder: (black, 0.10'f32), brSpecular: (white, 0.95'f32), brShadow: (black, 0.05'f32),
     brAccentSoft: (palette.accent, 0.20'f32), brSkeleton: (black, 0.05'f32), brIconDim: (palette.muted, 0.6'f32),
     brPanel: (palette.bg, 0.94'f32)]
