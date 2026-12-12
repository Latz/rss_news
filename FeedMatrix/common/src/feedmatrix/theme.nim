## FeedMatrix's colour themes: a Radix Colors gray scale (backgrounds, lines, text) with a matching accent scale
## (bar, hover, selection, accent text), values from @radix-ui/colors 3.0.0, steps as Radix means them:
## 1-2 backgrounds, 3-5 component states, 6-8 borders, 9-10 solid, 11-12 text. Light themes take the accent 20 %
## from step 11 towards 12: teal 11 and amber 11 are just under 4.5:1 on white.
from reader2/settings import Themes

const AutoTheme* = "auto"   ## the desktop's light / dark mode and accent colour (win.systemTheme names the palette)

type Palette* = object
  dark*: bool
  bg*, panel*, bar*, row*, line*, text*, bright*, dim*, dimmer*, accent*, stripe*, hover*, sel*, selDim*: uint32
  hot*, good*, bad*, warn*, star*: uint32
  heat*: array[6, uint32]       # ageHeat colours: now, 15 min, 1 h, 6 h, 1 day, 3 days

const Palettes* = [
  ("blue-dark", Palette(dark: true, bg: 0x111113, panel: 0x18191b, bar: 0x111927, row: 0x212225, line: 0x363a3f, text: 0xced1d5, bright: 0xedeef0, dim: 0xb0b4ba, dimmer: 0x5a6169, accent: 0x70b8ff, stripe: 0x212225, hover: 0x0d2847, sel: 0x004074, selDim: 0x2e3135, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0x696e77u32])),
  ("violet-dark", Palette(dark: true, bg: 0x121113, panel: 0x1a191b, bar: 0x1b1525, row: 0x232225, line: 0x3c393f, text: 0xd2d0d6, bright: 0xeeeef0, dim: 0xb5b2bc, dimmer: 0x625f69, accent: 0xbaa7ff, stripe: 0x232225, hover: 0x291f43, sel: 0x3c2e69, selDim: 0x323035, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0x6f6d78u32])),
  ("teal-dark", Palette(dark: true, bg: 0x101211, panel: 0x171918, bar: 0x111c1b, row: 0x202221, line: 0x373b39, text: 0xccd2d0, bright: 0xeceeed, dim: 0xadb5b2, dimmer: 0x5b625f, accent: 0x0bd8b6, stripe: 0x202221, hover: 0x0d2d2a, sel: 0x084843, selDim: 0x2e3130, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0x63706bu32])),
  ("grass-dark", Palette(dark: true, bg: 0x111210, panel: 0x181917, bar: 0x141a15, row: 0x212220, line: 0x383a36, text: 0xced2cc, bright: 0xeceeec, dim: 0xafb5ad, dimmer: 0x5c625b, accent: 0x71d083, stripe: 0x212220, hover: 0x1b2a1e, sel: 0x25482d, selDim: 0x2f312e, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0x687066u32])),
  ("amber-dark", Palette(dark: true, bg: 0x111110, panel: 0x191918, bar: 0x1d180f, row: 0x222221, line: 0x3b3a37, text: 0xd2d0cc, bright: 0xeeeeec, dim: 0xb5b3ad, dimmer: 0x62605b, accent: 0xffca16, stripe: 0x222221, hover: 0x302008, sel: 0x4d3000, selDim: 0x31312e, hot: 0xffa057, good: 0x71d083, bad: 0xff9592, warn: 0xffca16, star: 0xffe629,
    heat: [0xf76b15u32, 0xffc53du32, 0xffe629u32, 0x71d083u32, 0x0bd8b6u32, 0x6f6d66u32])),
  ("blue-light", Palette(dark: false, bg: 0xfcfcfd, panel: 0xf9f9fb, bar: 0xf4faff, row: 0xf0f0f3, line: 0xd9d9e0, text: 0x1c2024, bright: 0x1c2024, dim: 0x60646c, dimmer: 0x8b8d98, accent: 0x0e67b9, stripe: 0xf9f9fb, hover: 0xe6f4fe, sel: 0xc2e5ff, selDim: 0xe0e1e6, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0x80838du32])),
  ("violet-light", Palette(dark: false, bg: 0xfdfcfd, panel: 0xfaf9fb, bar: 0xfaf8ff, row: 0xf2eff3, line: 0xdbd8e0, text: 0x211f26, bright: 0x211f26, dim: 0x65636d, dimmer: 0x8e8c99, accent: 0x5a48a7, stripe: 0xfaf9fb, hover: 0xf4f0fe, sel: 0xe1d9ff, selDim: 0xe3dfe6, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0x84828eu32])),
  ("teal-light", Palette(dark: false, bg: 0xfbfdfc, panel: 0xf7f9f8, bar: 0xf3fbf9, row: 0xeef1f0, line: 0xd7dad9, text: 0x1a211e, bright: 0x1a211e, dim: 0x5f6563, dimmer: 0x868e8b, accent: 0x037767, stripe: 0xf7f9f8, hover: 0xe0f8f3, sel: 0xb8eae0, selDim: 0xdfe2e0, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0x7c8481u32])),
  ("grass-light", Palette(dark: false, bg: 0xfcfdfc, panel: 0xf8faf8, bar: 0xf5fbf5, row: 0xeff1ef, line: 0xd7dad7, text: 0x1d211c, bright: 0x1d211c, dim: 0x60655f, dimmer: 0x898e87, accent: 0x287137, stripe: 0xf8faf8, hover: 0xe9f6e9, sel: 0xc9e8ca, selDim: 0xdfe2df, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0x7f847du32])),
  ("amber-light", Palette(dark: false, bg: 0xfdfdfc, panel: 0xf9f9f8, bar: 0xfefbe9, row: 0xf1f0ef, line: 0xdad9d6, text: 0x21201c, bright: 0x21201c, dim: 0x63635e, dimmer: 0x8d8d86, accent: 0x995a07, stripe: 0xf9f9f8, hover: 0xfff7c2, sel: 0xfbe577, selDim: 0xe2e1de, hot: 0xcc4e00, good: 0x2a7e3b, bad: 0xce2c31, warn: 0xab6400, star: 0x9e6c00,
    heat: [0xf76b15u32, 0xcc4e00u32, 0xab6400u32, 0x2a7e3bu32, 0x008573u32, 0x82827cu32])),
]

static:
  for themeIndex, (name, _) in Palettes: doAssert name == Themes[themeIndex], "theme names differ from reader2's Themes: " & name

proc palette*(name: string): tuple[ok: bool, p: Palette] =
  for (candidateName, candidate) in Palettes:
    if candidateName == name: return (true, candidate)
