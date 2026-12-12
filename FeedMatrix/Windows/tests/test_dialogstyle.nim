import feedmatrix/dialogstyle
from ../../common/src/feedmatrix/state import applyTheme, activePalette

for theme in ["blue-dark", "blue-light"]:
  doAssert applyTheme(theme)
  let glass = dialogPalette()
  doAssert glass.bg == int(activePalette.bg) and glass.accent == int(activePalette.accent)
  doAssert glass.dark == activePalette.dark
echo "ok"
