## The colours of PaperRadar, dark (the original terminal look: black and amber) and light. The painters read them
## through `pal`, so switching is one `setPalette` and a repaint.

type Palette* = object
  bgCol*, rowAltCol*, rowSelCol*, headBgCol*, amberCol*, textHiCol*, textMidCol*, textLoCol*, greenCol*, lineCol*, insPanelCol*: uint32

const
  DarkPalette* = Palette(bgCol: 0x0B0B0B'u32, rowAltCol: 0x101010'u32, rowSelCol: 0x2B2100'u32, headBgCol: 0x1C1500'u32,
                         amberCol: 0xFFB000'u32, textHiCol: 0xEDE6D6'u32, textMidCol: 0xB5AC98'u32, textLoCol: 0x6F6755'u32,
                         greenCol: 0x3FD07A'u32, lineCol: 0x2A2410'u32, insPanelCol: 0x15110A'u32)
  LightPalette* = Palette(bgCol: 0xF7F5F0'u32, rowAltCol: 0xEFECE4'u32, rowSelCol: 0xFFE7B0'u32, headBgCol: 0xE7E1D2'u32,
                          amberCol: 0xA35A00'u32, textHiCol: 0x1E1B14'u32, textMidCol: 0x4F4939'u32, textLoCol: 0x8C8470'u32,
                          greenCol: 0x16854A'u32, lineCol: 0xCFC8B4'u32, insPanelCol: 0xEDE7D8'u32)

var
  pal*: Palette = DarkPalette
  paletteDark*: bool = true

proc setPalette*(dark: bool) =
  paletteDark = dark
  pal = if dark: DarkPalette else: LightPalette
