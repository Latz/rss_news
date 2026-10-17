## The colours of PaperDesk, dark and light. The painters read them through `pal`, so switching is one `setPalette`
## and a repaint.

type Palette* = object
  bgCol*, panelCol*, cardCol*, cardHoverCol*, edgeCol*, accentCol*, accentDimCol*: uint32
  textHiCol*, textMidCol*, textLoCol*, greenCol*, amberCol*, redCol*: uint32
  btnCol*, btnHotCol*, sideHoverCol*, searchCol*, searchFocusCol*, trackCol*, thumbCol*, thumbHotCol*: uint32

const
  DarkPalette* = Palette(bgCol: 0x14171C'u32, panelCol: 0x1A1E25'u32, cardCol: 0x20252E'u32, cardHoverCol: 0x262C37'u32,
                         edgeCol: 0x2E3541'u32, accentCol: 0x4C8DFF'u32, accentDimCol: 0x24385B'u32,
                         textHiCol: 0xECEFF4'u32, textMidCol: 0xA9B1BE'u32, textLoCol: 0x6C7584'u32,
                         greenCol: 0x43C487'u32, amberCol: 0xF0B43C'u32, redCol: 0xE5645F'u32,
                         btnCol: 0x2A303B'u32, btnHotCol: 0x3A4352'u32, sideHoverCol: 0x232934'u32,
                         searchCol: 0x1D222A'u32, searchFocusCol: 0x1F2A3E'u32, trackCol: 0x1A1E25'u32,
                         thumbCol: 0x4A5363'u32, thumbHotCol: 0x7C8798'u32)
  LightPalette* = Palette(bgCol: 0xF3F5F8'u32, panelCol: 0xE8ECF2'u32, cardCol: 0xFFFFFF'u32, cardHoverCol: 0xF0F4FB'u32,
                          edgeCol: 0xD2D9E3'u32, accentCol: 0x2F6FEB'u32, accentDimCol: 0xD3E2FF'u32,
                          textHiCol: 0x14181F'u32, textMidCol: 0x485364'u32, textLoCol: 0x7B8798'u32,
                          greenCol: 0x1A9A60'u32, amberCol: 0xB07200'u32, redCol: 0xD0433E'u32,
                          btnCol: 0xE2E7EE'u32, btnHotCol: 0xCFD8E4'u32, sideHoverCol: 0xDEE4ED'u32,
                          searchCol: 0xFFFFFF'u32, searchFocusCol: 0xEAF1FF'u32, trackCol: 0xE6EAF0'u32,
                          thumbCol: 0xB3BDCB'u32, thumbHotCol: 0x8694A8'u32)

var
  pal*: Palette = DarkPalette
  paletteDark*: bool = true

proc setPalette*(dark: bool) =
  paletteDark = dark
  pal = if dark: DarkPalette else: LightPalette
