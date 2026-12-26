## The dialog windows look like the main window: its theme colours, its font, square and opaque like draw.drawPicker.
##
## Input:  the palette and font name of the shared state.
## Output: dialogPalette: the colours for the dialogs; installDialogStyle: every dialog opened from then on uses them.
import std/[os, strutils]
import glassui/[palette, glassdialog]
from ../../../common/src/feedmatrix/state/state import activePalette, fontName

const FontDirs = [r"C:\Windows\Fonts", r"C:\Users\Public\Fonts"]

proc dialogPalette*(): GlassPalette =
  let colors = activePalette
  GlassPalette(bg: int(colors.bar), text: int(colors.bright), muted: int(colors.dim), accent: int(colors.accent), hot: int(colors.hot),
               dark: colors.dark, tintAlpha: 1, flat: true)

proc dialogProvider(): GlassPalette =
  ## Called for every opened popup: the theme and `:font` changes show up in the next one.
  # shortcut: font file guessed as <name without spaces>.ttf (CascadiaMono.ttf, consola needs no match: Segoe UI stays), upgrade: read the font registry
  let file = fontName.replace(" ", "") & ".ttf"
  for dir in FontDirs:
    if fileExists(dir / file): glassFontPath = dir / file; break
  dialogPalette()

proc installDialogStyle*() = setPaletteProvider(dialogProvider)
