## Ticker colour palettes for the theme presets (System Default / Light / Dark /
## Custom). Pure logic, no Win32 -- see tests/test_theme.nim.

import ./config

type Palette* = object
  ## All 0xRRGGBB.
  bg*, text*, accent*, newColor*, oldColor*, hamBg*, hamIcon*, loadColor*: int

proc blend*(a, b: int, weightB: int): int =
  ## Per-channel mix of two 0xRRGGBB colours; weightB in 0..100 is b's share.
  for shift in [16, 8, 0]:
    let ca = (a shr shift) and 0xFF
    let cb = (b shr shift) and 0xFF
    result = result or (((ca * (100 - weightB) + cb * weightB) div 100) shl shift)

proc luminance*(rgb: int): int =
  ## Perceived brightness 0..255 (Rec. 601 weights).
  (((rgb shr 16) and 0xFF) * 299 + ((rgb shr 8) and 0xFF) * 587 + (rgb and 0xFF) * 114) div 1000

proc isDark*(mode: ThemeMode, customBg: int, systemDark: bool): bool =
  case mode
  of thSystem: systemDark
  of thLight:  false
  of thDark:   true
  of thCustom: luminance(customBg) < 128

proc resolvePalette*(mode: ThemeMode, customBg, customText, customAccent: int,
                     systemDark: bool): Palette =
  var bg, text, accent, newColor: int
  case mode
  of thCustom:
    bg = customBg; text = customText; accent = customAccent
    newColor = if luminance(customBg) < 128: 0xFF6464 else: 0xC82828
  else:
    if isDark(mode, customBg, systemDark):
      bg = 0x141414; text = 0xF0F0F0; accent = 0x409CFF; newColor = 0xFF6464
    else:
      bg = 0xF3F3F3; text = 0x1E1E1E; accent = 0x0067C0; newColor = 0xC82828
  Palette(bg: bg, text: text, accent: accent, newColor: newColor,
          oldColor:  blend(text, bg, 45),   # dimmed (old) headlines
          hamBg:     blend(bg, text, 8),
          hamIcon:   text,
          loadColor: blend(text, bg, 15))
