import ../src/midashigawa/[config, theme]

proc check(name: string, ok: bool) =
  if not ok:
    echo "  [FAIL] ", name
    quit(1)
  echo "  [OK] ", name

check "blend 0 keeps a, 100 gives b", blend(0x102030, 0xF0E0D0, 0) == 0x102030 and
                                      blend(0x102030, 0xF0E0D0, 100) == 0xF0E0D0
check "blend mixes per channel", blend(0x000000, 0xFEFEFE, 50) == 0x7F7F7F
check "luminance of black/white", luminance(0) == 0 and luminance(0xFFFFFF) == 255
check "system mode follows the system", isDark(thSystem, 0, true) and not isDark(thSystem, 0, false)
check "light/dark ignore the system", not isDark(thLight, 0, true) and isDark(thDark, 0xFFFFFF, false)
check "custom decides by background luminance",
  isDark(thCustom, 0x101010, false) and not isDark(thCustom, 0xF0F0F0, true)
let dark  = resolvePalette(thDark,  0, 0, 0, false)
let light = resolvePalette(thLight, 0, 0, 0, true)
check "dark preset keeps the original colours", dark.bg == 0x141414 and dark.text == 0xF0F0F0
check "light differs from dark", light.bg != dark.bg and light.text != dark.text
check "system palette follows systemDark", resolvePalette(thSystem, 0, 0, 0, true) == dark and
                                          resolvePalette(thSystem, 0, 0, 0, false) == light
let cust = resolvePalette(thCustom, 0x123456, 0xABCDEF, 0x00FF00, false)
check "custom uses the user colours", cust.bg == 0x123456 and cust.text == 0xABCDEF and cust.accent == 0x00FF00
check "old colour lies between text and bg", cust.oldColor == blend(0xABCDEF, 0x123456, 45)
