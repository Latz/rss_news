## The window palette shared by the main window and the dialogs: the colours for the dark / light system
## theme (read from the registry, like Explorer does) and the matching Direct2D brush set (glass look).

import winim/lean
import ./gpu

type
  Palette* = object
    ## All 0xRRGGBB.
    bg*, text*, muted*, accent*, onAccent*, hot*: int
    dark*: bool
    tintAlpha*: float32   # opacity of the window surface (rest is the blurred desktop)

proc rgbf*(rgb: int, alpha: float32 = 1.0): ColorF = color((rgb shr 16) and 0xFF, (rgb shr 8) and 0xFF, rgb and 0xFF, alpha)

proc systemUsesDark*(): bool =
  var lightThemeFlag, size: DWORD = 4
  RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
               "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr lightThemeFlag, addr size) == 0 and lightThemeFlag == 0

type ThemeMode* = enum
  tmAuto,    ## follow the Windows setting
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
  if gThemeMode == tmDark or (gThemeMode == tmAuto and systemUsesDark()):
    Palette(bg: 0x14181E, text: 0xECEDEF, muted: 0x9298A2, accent: 0x5B9BFF, onAccent: 0xFFFFFF,
            hot: 0xFFA552, dark: true, tintAlpha: 0.74)
  else:
    Palette(bg: 0xF3F5F9, text: 0x1E2025, muted: 0x636872, accent: 0x2F6FDE, onAccent: 0xFFFFFF,
            hot: 0xD9480F, dark: false, tintAlpha: 0.72)

proc withOpacity*(palette: Palette, percent: int): Palette =
  ## The palette with the reader's window opacity (percent) as the surface alpha, instead of the theme's default.
  result = palette
  result.tintAlpha = clamp(percent, 30, 100).float32 / 100

proc brushColors*(palette: Palette): array[Brush, ColorF] =
  ## Dark: white glass on a dark tint, light rim. Light: bright milky glass,
  ## darker rim. The legacy ticker roles (brHamBg/brHamIcon/brLoad) are kept
  ## filled but unused by the newsboard drawing code.
  let white = 0xFFFFFF
  let black = 0x000000
  if palette.dark:
    [brNew: rgbf(palette.onAccent), brOld: rgbf(palette.muted), brNormal: rgbf(palette.text), brAccent: rgbf(palette.accent),
     brHamBg: rgbf(white, 0.12), brHamIcon: rgbf(white, 0.15), brLoad: rgbf(palette.bg), brHighlight: rgbf(palette.hot),
     brTint: rgbf(palette.bg, palette.tintAlpha), brGlass: rgbf(white, 0.07), brGlassHover: rgbf(white, 0.13),
     brGlassBorder: rgbf(white, 0.15), brSpecular: rgbf(white, 0.30), brShadow: rgbf(black, 0.10),
     brAccentSoft: rgbf(palette.accent, 0.32), brSkeleton: rgbf(white, 0.09), brIconDim: rgbf(palette.muted, 0.6), brPanel: rgbf(palette.bg, 0.94)]
  else:
    [brNew: rgbf(palette.onAccent), brOld: rgbf(palette.muted), brNormal: rgbf(palette.text), brAccent: rgbf(palette.accent),
     brHamBg: rgbf(white, 0.8), brHamIcon: rgbf(black, 0.10), brLoad: rgbf(palette.bg), brHighlight: rgbf(palette.hot),
     brTint: rgbf(palette.bg, palette.tintAlpha), brGlass: rgbf(white, 0.55), brGlassHover: rgbf(white, 0.85),
     brGlassBorder: rgbf(black, 0.10), brSpecular: rgbf(white, 0.95), brShadow: rgbf(black, 0.05),
     brAccentSoft: rgbf(palette.accent, 0.20), brSkeleton: rgbf(black, 0.05), brIconDim: rgbf(palette.muted, 0.6), brPanel: rgbf(palette.bg, 0.94)]
