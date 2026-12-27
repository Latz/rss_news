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
  ## The theme's colours as the glass windows need them.
  ## Input:  none (activePalette)
  ## Output: the palette
  let colors = activePalette
  GlassPalette(bg: int(colors.bar), text: int(colors.bright), muted: int(colors.dim), accent: int(colors.accent), hot: int(colors.hot),
               dark: colors.dark, tintAlpha: 1, flat: true)

proc useMainFont() =
  ## The glass windows take the main window's font, if its file is found.
  ## Input:  none (fontName)
  ## Output: glassFontPath; unchanged when there is no such file
  # shortcut: font file guessed as <name without spaces>.ttf (CascadiaMono.ttf, consola needs no match: Segoe UI stays), upgrade: read the font registry
  let file = fontName.replace(" ", "") & ".ttf"
  for dir in FontDirs:
    if fileExists(dir / file): glassFontPath = dir / file; break

proc dialogProvider(): GlassPalette =
  ## Called for every opened popup: the theme and `:font` changes show up in the next one.
  ## Input:  none (theme and font of the shared state)
  ## Output: the palette, glassFontPath
  useMainFont()
  dialogPalette()

proc lineToEm*(ttf: string): float32 =
  ## (ascent - descent) / em of a TrueType file: ImGui's font size is the first, the main window's (DirectWrite) the second.
  ## Input:  ttf: the file's bytes
  ## Output: the ratio, 1.2 when the file cannot be read as a font
  proc number(at: int): int =
    ## A 16-bit big-endian number of the file.
    ## Input:  at: index into `ttf`
    ## Output: the number, 0 behind the end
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
  ## The scale that gives the glass windows the main window's text size.
  ## Input:  none (font and scale of the shared state)
  ## Output: the factor for openGlassDialog
  useMainFont()
  let ttf = try: readFile(glassFontPath) except IOError: ""
  float32(fontPt) * dpiScale * lineToEm(ttf) / 17   # 17: openGlassDialog's size at fontScale 1

proc installDialogStyle*() =
  ## From now on every glass window has the main window's colours and font.
  ## Input:  none
  ## Output: the palette provider of glassui
  setPaletteProvider(dialogProvider)
