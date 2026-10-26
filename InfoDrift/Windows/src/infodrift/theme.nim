## Ticker colour palettes for the theme presets (System Default / Dark Minimal /
## Paper & Ink / Cyberpunk / Solarized Dark+Light / Nord / Dracula / Gruvbox / Custom). Pure logic, no Win32 -- see
## tests/test_theme.nim.

import std/math
import ./config

type
  Palette* = object
    ## All 0xRRGGBB.
    bg*, text*, accent*, newColor*, oldColor*, hamBg*, hamIcon*, loadColor*, highlightColor*: int

  PresetColors* = tuple[bg, text, accent, muted: int]   # muted = dimmed (old) headlines

proc blend*(colorA, colorB: int, weightB: int): int =
  ## Per-channel mix of two 0xRRGGBB colours; weightB in 0..100 is b's share.
  for shift in [16, 8, 0]:
    let channelA = (colorA shr shift) and 0xFF
    let channelB = (colorB shr shift) and 0xFF
    result = result or (((channelA * (100 - weightB) + channelB * weightB) div 100) shl shift)

proc swapRb*(color: int): int =
  ## 0xRRGGBB <-> 0xBBGGRR (Win32 COLORREF); its own inverse.
  ((color and 0xFF) shl 16) or (color and 0xFF00) or ((color shr 16) and 0xFF)

proc luminance*(rgb: int): int =
  ## Perceived brightness 0..255 (Rec. 601 weights).
  (((rgb shr 16) and 0xFF) * 299 + ((rgb shr 8) and 0xFF) * 587 + (rgb and 0xFF) * 114) div 1000

proc presetColors*(kind: ThemeKind): PresetColors =
  ## The fixed colours of a named preset (tkSystem/tkCustom have none: zero).
  case kind
  of tkDarkMinimal: (bg: 0x1E1E1E, text: 0xE0E0E0, accent: 0x0078D4, muted: 0x888888)
  of tkPaperInk:    (bg: 0xF7F6F3, text: 0x111111, accent: 0xC0392B, muted: 0x666666)
  of tkCyberpunk:   (bg: 0x0D0B18, text: 0x00F3FF, accent: 0xFF0055, muted: 0x9D00FF)
  of tkSolarizedDark:  (bg: 0x002B36, text: 0x93A1A1, accent: 0xB58900, muted: 0x657B83)
  of tkSolarizedLight: (bg: 0xFDF6E3, text: 0x586E75, accent: 0xCB4B16, muted: 0x93A1A1)
  of tkNord:        (bg: 0x2E3440, text: 0xD8DEE9, accent: 0x88C0D0, muted: 0x81A1C1)
  of tkDracula:     (bg: 0x282A36, text: 0xF8F8F2, accent: 0xFF79C6, muted: 0x6272A4)
  of tkGruvbox:     (bg: 0x282828, text: 0xEBDBB2, accent: 0xFE8019, muted: 0xA89984)
  else:             (bg: 0, text: 0, accent: 0, muted: 0)

proc isPreset*(kind: ThemeKind): bool =
  ## True for the named presets with fixed colours (not System/Custom).
  kind in {tkDarkMinimal, tkPaperInk, tkCyberpunk, tkSolarizedDark,
                                             tkSolarizedLight, tkNord, tkDracula, tkGruvbox}

proc applyThemePreset*(kind: ThemeKind, cfg: var Config) =
  ## Selecting a named preset copies its colours into the custom colour
  ## fields (so the Advanced window shows them and editing one there turns the
  ## theme into Custom) and makes it the active theme. System/Custom keep the
  ## colours as they are.
  cfg.themeKind = kind
  if isPreset(kind):
    let preset = presetColors(kind)
    cfg.customBg = preset.bg; cfg.customText = preset.text; cfg.customAccent = preset.accent

proc isDark*(kind: ThemeKind, customBg: int, systemDark: bool): bool =
  ## Whether dialogs and menus should be dark for this theme.
  case kind
  of tkSystem: systemDark
  of tkCustom: luminance(customBg) < 128
  else:        luminance(presetColors(kind).bg) < 128

proc resolvePalette*(kind: ThemeKind, customBg, customText, customAccent, customHighlight: int,
                     systemDark: bool): Palette =
  ## The concrete colours the ticker draws with: System follows Windows
  ## light/dark, Custom uses the user's colours, presets their fixed ones.
  var background, text, accent, newColor, muted: int
  case kind
  of tkSystem:   # fixed light/dark pair chosen by the Windows app mode
    if systemDark:
      background = 0x141414; text = 0xF0F0F0; accent = 0x409CFF; newColor = 0xFF6464
    else:
      background = 0xF3F3F3; text = 0x1E1E1E; accent = 0x0067C0; newColor = 0xC82828
    muted = blend(text, background, 45)
  of tkCustom:   # muted is derived, since the user picks only bg/text/accent
    background = customBg; text = customText; accent = customAccent; newColor = customAccent
    muted = blend(text, background, 45)
  else:
    let preset = presetColors(kind)
    background = preset.bg; text = preset.text; accent = preset.accent; newColor = preset.accent; muted = preset.muted
  # derived colours: hamburger button background/icon and the loading indicator
  Palette(bg: background, text: text, accent: accent, newColor: newColor,
          oldColor:  muted,               # dimmed (old) headlines
          hamBg:     blend(background, text, 8),
          hamIcon:   text,
          loadColor: if kind.isPreset: muted else: blend(text, background, 15),
          highlightColor: customHighlight)   # independent of theme -- see Advanced Settings

# ── contrast (WCAG 2.x, as required by BITV: text 4.5:1, interface parts 3:1) ──

proc channelLinear(value: int): float =
  let scaled = value.float / 255.0
  if scaled <= 0.03928: scaled / 12.92 else: pow((scaled + 0.055) / 1.055, 2.4)

proc relativeLuminance*(rgb: int): float =
  0.2126 * channelLinear((rgb shr 16) and 0xFF) + 0.7152 * channelLinear((rgb shr 8) and 0xFF) +
    0.0722 * channelLinear(rgb and 0xFF)

proc contrastRatio*(colorA, colorB: int): float =
  ## WCAG contrast ratio of two 0xRRGGBB colours, 1.0 .. 21.0.
  let luminanceA = relativeLuminance(colorA)
  let luminanceB = relativeLuminance(colorB)
  (max(luminanceA, luminanceB) + 0.05) / (min(luminanceA, luminanceB) + 0.05)

proc ensureContrast*(foreground, background: int, minRatio: float): int =
  ## `fg`, moved towards white or black (whichever contrasts more with `bg`) just far enough to reach `minRatio`
  ## against `bg`; unchanged when it already does.
  if contrastRatio(foreground, background) >= minRatio: return foreground
  let target = if contrastRatio(0xFFFFFF, background) >= contrastRatio(0x000000, background): 0xFFFFFF else: 0x000000
  result = target
  for weight in countup(4, 100, 4):
    let candidate = blend(foreground, target, weight)
    if contrastRatio(candidate, background) >= minRatio: return candidate
