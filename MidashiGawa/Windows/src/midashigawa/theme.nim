## Ticker colour palettes for the theme presets (System Default / Dark Minimal /
## Paper & Ink / Cyberpunk / Custom). Pure logic, no Win32 -- see
## tests/test_theme.nim.

import ./config

type
  Palette* = object
    ## All 0xRRGGBB.
    bg*, text*, accent*, newColor*, oldColor*, hamBg*, hamIcon*, loadColor*, highlightColor*: int

  PresetColors* = tuple[bg, text, accent, muted: int]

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
  else:             (bg: 0, text: 0, accent: 0, muted: 0)

proc isPreset*(kind: ThemeKind): bool = kind in {tkDarkMinimal, tkPaperInk, tkCyberpunk}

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
  var background, text, accent, newColor, muted: int
  case kind
  of tkSystem:
    if systemDark:
      background = 0x141414; text = 0xF0F0F0; accent = 0x409CFF; newColor = 0xFF6464
    else:
      background = 0xF3F3F3; text = 0x1E1E1E; accent = 0x0067C0; newColor = 0xC82828
    muted = blend(text, background, 45)
  of tkCustom:
    background = customBg; text = customText; accent = customAccent; newColor = customAccent
    muted = blend(text, background, 45)
  else:
    let preset = presetColors(kind)
    background = preset.bg; text = preset.text; accent = preset.accent; newColor = preset.accent; muted = preset.muted
  Palette(bg: background, text: text, accent: accent, newColor: newColor,
          oldColor:  muted,               # dimmed (old) headlines
          hamBg:     blend(background, text, 8),
          hamIcon:   text,
          loadColor: if kind.isPreset: muted else: blend(text, background, 15),
          highlightColor: customHighlight)   # independent of theme -- see Advanced Settings
