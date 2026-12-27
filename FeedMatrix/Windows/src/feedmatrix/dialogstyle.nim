## The dialog windows look like the main window: its theme colours, its font, square and opaque like draw.drawPicker.
##
## Input:  the palette and font name of the shared state.
## Output: dialogPalette: the colours for the dialogs; installDialogStyle: every dialog opened from then on uses them;
##         dialogFontScale: the fontScale that makes a dialog's text as large as the main window's.
import std/[os, strutils]
import glassui/[palette, glassdialog]
from ../../../common/src/feedmatrix/state/state import activePalette, fontName, fontPt, dpiScale

const FontDirs = [r"C:\Windows\Fonts", r"C:\Users\Public\Fonts"]

proc dialogPalette*(): GlassPalette =
  let colors = activePalette
  GlassPalette(bg: int(colors.bar), text: int(colors.bright), muted: int(colors.dim), accent: int(colors.accent), hot: int(colors.hot),
               dark: colors.dark, tintAlpha: 1, flat: true)

proc useMainFont() =
  # shortcut: font file guessed as <name without spaces>.ttf (CascadiaMono.ttf, consola needs no match: Segoe UI stays), upgrade: read the font registry
  let file = fontName.replace(" ", "") & ".ttf"
  for dir in FontDirs:
    if fileExists(dir / file): glassFontPath = dir / file; break

proc dialogProvider(): GlassPalette =
  ## Called for every opened popup: the theme and `:font` changes show up in the next one.
  useMainFont()
  dialogPalette()

proc lineToEm*(ttf: string): float32 =
  ## (ascent - descent) / em of a TrueType file: ImGui's font size is the first, the main window's (DirectWrite) the second.
  proc number(at: int): int =
    if at + 1 < ttf.len: ttf[at].ord shl 8 or ttf[at + 1].ord else: 0
  var em, line = 0
  for table in 0 ..< number(4):
    let entry = 12 + 16 * table
    if entry + 16 > ttf.len: break
    let start = number(entry + 8) shl 16 or number(entry + 10)
    case ttf[entry ..< entry + 4]
    of "head": em = number(start + 18)
    of "hhea": line = number(start + 4) + 0x10000 - number(start + 6)   # the descent is a negative int16
    else: discard
  if em > 0 and line > 0: line / em else: 1.2

proc dialogFontScale*(): float32 =
  useMainFont()
  let ttf = try: readFile(glassFontPath) except IOError: ""
  float32(fontPt) * dpiScale * lineToEm(ttf) / 17   # 17: openGlassDialog's size at fontScale 1

proc installDialogStyle*() = setPaletteProvider(dialogProvider)
