import infodrift/[config, theme]

proc check(name: string, ok: bool) =
  if not ok:
    echo "  [FAIL] ", name
    quit(1)
  echo "  [OK] ", name

check "blend 0 keeps a, 100 gives b", blend(0x102030, 0xF0E0D0, 0) == 0x102030 and
                                      blend(0x102030, 0xF0E0D0, 100) == 0xF0E0D0
check "blend mixes per channel", blend(0x000000, 0xFEFEFE, 50) == 0x7F7F7F
check "luminance of black/white", luminance(0) == 0 and luminance(0xFFFFFF) == 255

check "presets have the specified colours",
  presetColors(tkDarkMinimal) == (bg: 0x1E1E1E, text: 0xE0E0E0, accent: 0x0078D4, muted: 0x888888) and
  presetColors(tkPaperInk)    == (bg: 0xF7F6F3, text: 0x111111, accent: 0xC0392B, muted: 0x666666) and
  presetColors(tkCyberpunk)   == (bg: 0x0D0B18, text: 0x00F3FF, accent: 0xFF0055, muted: 0x9D00FF)
check "only the named themes are presets",
  isPreset(tkDarkMinimal) and isPreset(tkPaperInk) and isPreset(tkCyberpunk) and
  isPreset(tkSolarizedDark) and isPreset(tkSolarizedLight) and isPreset(tkNord) and
  isPreset(tkDracula) and isPreset(tkGruvbox) and
  not isPreset(tkSystem) and not isPreset(tkCustom)

check "system dialogs follow Windows", isDark(tkSystem, 0, true) and not isDark(tkSystem, 0, false)
check "solarized light is light, nord/dracula/gruvbox are dark",
  not isDark(tkSolarizedLight, 0, true) and isDark(tkNord, 0, false) and
  isDark(tkDracula, 0, false) and isDark(tkGruvbox, 0, false)

check "presets decide dark/light by their background",
  isDark(tkDarkMinimal, 0, false) and isDark(tkCyberpunk, 0xFFFFFF, false) and
  not isDark(tkPaperInk, 0, true)
check "custom decides by its background",
  isDark(tkCustom, 0x101010, false) and not isDark(tkCustom, 0xF0F0F0, true)

let dark = resolvePalette(tkDarkMinimal, 0, 0, 0, 0xFFC107, false)
check "palette of a preset uses its colours",
  dark.bg == 0x1E1E1E and dark.text == 0xE0E0E0 and dark.accent == 0x0078D4 and
  dark.newColor == 0x0078D4 and dark.oldColor == 0x888888
let cyber = resolvePalette(tkCyberpunk, 0, 0, 0, 0xFFC107, true)
check "cyberpunk palette", cyber.bg == 0x0D0B18 and cyber.text == 0x00F3FF and cyber.oldColor == 0x9D00FF
check "system palette follows Windows",
  resolvePalette(tkSystem, 0, 0, 0, 0, true).bg == 0x141414 and
  resolvePalette(tkSystem, 0, 0, 0, 0, false).bg == 0xF3F3F3
let cust = resolvePalette(tkCustom, 0x123456, 0xABCDEF, 0x00FF00, 0xFFC107, false)
check "custom uses the user colours", cust.bg == 0x123456 and cust.text == 0xABCDEF and
                                      cust.accent == 0x00FF00 and cust.newColor == 0x00FF00
check "custom dims towards the background", cust.oldColor == blend(0xABCDEF, 0x123456, 45)

check "highlightColor is the user's chosen colour, independent of theme",
  dark.highlightColor == 0xFFC107 and cyber.highlightColor == 0xFFC107 and cust.highlightColor == 0xFFC107
check "a different highlight colour carries straight through",
  resolvePalette(tkSystem, 0, 0, 0, 0xABCDEF, true).highlightColor == 0xABCDEF

var cfg = defaultConfig()
applyThemePreset(tkCyberpunk, cfg)
check "applying a preset selects it and fills the custom colours",
  cfg.themeKind == tkCyberpunk and cfg.customBg == 0x0D0B18 and
  cfg.customText == 0x00F3FF and cfg.customAccent == 0xFF0055
applyThemePreset(tkCustom, cfg)
check "choosing Custom keeps the colours", cfg.themeKind == tkCustom and cfg.customBg == 0x0D0B18
applyThemePreset(tkSystem, cfg)
check "choosing System keeps the colours", cfg.themeKind == tkSystem and cfg.customAccent == 0xFF0055
check "swapRb converts RGB to COLORREF order and back", swapRb(0x112233) == 0x332211 and swapRb(swapRb(0xABCDEF)) == 0xABCDEF
check "swapRb keeps grey values", swapRb(0x808080) == 0x808080

check "WCAG ratio of black on white is 21", abs(contrastRatio(0x000000, 0xFFFFFF) - 21.0) < 0.01
check "equal colours have ratio 1", abs(contrastRatio(0x777777, 0x777777) - 1.0) < 0.001
check "ensureContrast leaves a good colour alone", ensureContrast(0xE0E0E0, 0x1E1E1E, 4.5) == 0xE0E0E0
check "ensureContrast lifts Cyberpunk's dimmed colour to 4.5:1",
      contrastRatio(ensureContrast(0x9D00FF, 0x0D0B18, 4.5), 0x0D0B18) >= 4.5
check "ensureContrast darkens pale grey on paper",
      ensureContrast(0xAAAAAA, 0xF7F6F3, 4.5) < 0xAAAAAA and
      contrastRatio(ensureContrast(0xAAAAAA, 0xF7F6F3, 4.5), 0xF7F6F3) >= 4.5

block presets:
  var allReach = true
  for kind in [tkDarkMinimal, tkPaperInk, tkCyberpunk, tkSolarizedDark, tkSolarizedLight, tkNord, tkDracula, tkGruvbox]:
    let p = presetColors(kind)
    allReach = allReach and contrastRatio(ensureContrast(p.text, p.bg, 7.0), p.bg) >= 7.0 and
               contrastRatio(ensureContrast(p.muted, p.bg, 4.5), p.bg) >= 4.5 and
               contrastRatio(ensureContrast(p.accent, p.bg, 3.0), p.bg) >= 3.0
  check "every preset's dialog colours reach 7:1 / 4.5:1 / 3:1", allReach

