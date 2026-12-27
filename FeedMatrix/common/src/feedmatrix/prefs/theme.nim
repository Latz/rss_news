## FeedMatrix's colour themes: a Radix Colors gray scale (backgrounds, lines, text) with a matching accent scale
## (bar, hover, selection, accent text), values from @radix-ui/colors 3.0.0, steps as Radix means them:
## 1-2 backgrounds, 3-5 component states, 6-8 borders, 9-10 solid, 11-12 text. Light themes take the accent 20 %
## from step 11 towards 12: teal 11 and amber 11 are just under 4.5:1 on white.
##
## Input:  the name of a theme.
## Output: its palette (colours as 0xRRGGBB), ok = false for an unknown name; Palettes: all of them.
import std/strutils

const AutoTheme* = "auto"   ## the desktop's light / dark mode and accent colour (win.systemTheme names the palette)

type Palette* = object
  dark*: bool
  bg*, panel*, bar*, row*, line*, text*, bright*, dim*, dimmer*, accent*, stripe*, hover*, sel*, selDim*: uint32
  hot*, good*, bad*, warn*, star*: uint32
  heat*: array[6, uint32]       # ageHeat colours: now, 15 min, 1 h, 6 h, 1 day, 3 days

const  # what all dark and all light themes share; the last heat colour is the theme's own
  DarkBase = Palette(dark: true, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0])
  LightBase = Palette(dark: false, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0])

func withColors(base: Palette, colors: string): Palette =
  ## `base` with a theme's own colours, RRGGBB in the column order given at Palettes.
  ## Input:  base: what all dark or light themes share; colors: 15 colours, separated by spaces
  ## Output: the theme's palette
  let own = colors.splitWhitespace()
  doAssert own.len == 15, "a theme has 15 colours: " & colors
  result = base
  var column = 0
  for name, field in result.fieldPairs:
    when name in ["bg", "panel", "bar", "row", "line", "text", "bright",
                  "dim", "dimmer", "accent", "stripe", "hover", "sel", "selDim"]:
      field = fromHex[uint32](own[column])
      inc column
  result.heat[5] = fromHex[uint32](own[14])

const Palettes* = [
  #                                      bg     panel  bar    row    line   text   bright dim    dimmer accent stripe hover  sel    selDim heat[5]
  ("blue-dark",     DarkBase.withColors("111113 18191b 111927 212225 363a3f ced1d5 edeef0 b0b4ba 5a6169 70b8ff 212225 0d2847 004074 2e3135 696e77")),
  ("violet-dark",   DarkBase.withColors("121113 1a191b 1b1525 232225 3c393f d2d0d6 eeeef0 b5b2bc 625f69 baa7ff 232225 291f43 3c2e69 323035 6f6d78")),
  ("teal-dark",     DarkBase.withColors("101211 171918 111c1b 202221 373b39 ccd2d0 eceeed adb5b2 5b625f 0bd8b6 202221 0d2d2a 084843 2e3130 63706b")),
  ("grass-dark",    DarkBase.withColors("111210 181917 141a15 212220 383a36 ced2cc eceeec afb5ad 5c625b 71d083 212220 1b2a1e 25482d 2f312e 687066")),
  ("amber-dark",    DarkBase.withColors("111110 191918 1d180f 222221 3b3a37 d2d0cc eeeeec b5b3ad 62605b ffca16 222221 302008 4d3000 31312e 6f6d66")),
  ("blue-light",    LightBase.withColors("fcfcfd f9f9fb f4faff f0f0f3 d9d9e0 1c2024 1c2024 60646c 8b8d98 0e67b9 f9f9fb e6f4fe c2e5ff e0e1e6 80838d")),
  ("violet-light",  LightBase.withColors("fdfcfd faf9fb faf8ff f2eff3 dbd8e0 211f26 211f26 65636d 8e8c99 5a48a7 faf9fb f4f0fe e1d9ff e3dfe6 84828e")),
  ("teal-light",    LightBase.withColors("fbfdfc f7f9f8 f3fbf9 eef1f0 d7dad9 1a211e 1a211e 5f6563 868e8b 037767 f7f9f8 e0f8f3 b8eae0 dfe2e0 7c8481")),
  ("grass-light",   LightBase.withColors("fcfdfc f8faf8 f5fbf5 eff1ef d7dad7 1d211c 1d211c 60655f 898e87 287137 f8faf8 e9f6e9 c9e8ca dfe2df 7f847d")),
  ("amber-light",   LightBase.withColors("fdfdfc f9f9f8 fefbe9 f1f0ef dad9d6 21201c 21201c 63635e 8d8d86 995a07 f9f9f8 fff7c2 fbe577 e2e1de 82827c")),
]

proc palette*(name: string): tuple[ok: bool, p: Palette] =
  ## The colours of a theme.
  ## Input:  name: the theme's name
  ## Output: ok = false: no theme has this name; p: its colours
  for (candidateName, candidate) in Palettes:
    if candidateName == name: return (true, candidate)
