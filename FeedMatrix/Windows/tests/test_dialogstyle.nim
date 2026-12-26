## The dialogs take their colours from the theme in use.
##
## Input:  a dark and a light theme.
## Output: "ok", or a failed assertion.
import feedmatrix/dialogstyle
from ../../common/src/feedmatrix/state/state import applyTheme, activePalette

for theme in ["blue-dark", "blue-light"]:
  doAssert applyTheme(theme)
  let glass = dialogPalette()
  doAssert glass.flat and glass.bg == int(activePalette.bar) and glass.accent == int(activePalette.accent)
  doAssert glass.dark == activePalette.dark
echo "ok"
