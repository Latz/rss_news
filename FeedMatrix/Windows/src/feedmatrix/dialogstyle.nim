## The glass popups look like the main window: its theme colours and its font.
import std/[os, strutils]
import glassui/[palette, glassdialog]
from ../../../common/src/feedmatrix/state import activePalette, fontName

const FontDirs = [r"C:\Windows\Fonts", r"C:\Users\Public\Fonts"]

proc dialogPalette*(): GlassPalette =
  let colors = activePalette
  GlassPalette(bg: int(colors.bg), text: int(colors.bright), muted: int(colors.dim), accent: int(colors.accent), hot: int(colors.hot),
               dark: colors.dark, tintAlpha: if colors.dark: 0.74 else: 0.72)

proc dialogProvider(): GlassPalette =
  ## Called for every opened popup: the theme and `:font` changes show up in the next one.
  # shortcut: font file guessed as <name without spaces>.ttf (CascadiaMono.ttf, consola needs no match: Segoe UI stays), upgrade: read the font registry
  let file = fontName.replace(" ", "") & ".ttf"
  for dir in FontDirs:
    if fileExists(dir / file): glassFontPath = dir / file; break
  dialogPalette()

proc installDialogStyle*() = setPaletteProvider(dialogProvider)
