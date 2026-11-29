## Stand-in for ../../../src/gfx/theme.nim on Wayland: the light / dark choice; "auto" follows the desktop's colour
## scheme (Qt reads it from the portal). KWin draws the title bar in the desktop's colours.
from std/hashes import hash
import std/os
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

import thememode
export thememode

proc pqSystemDark(): bool {.importcpp: "pq::systemDark()", header: glue.}

proc systemUsesDark*(): bool = pqSystemDark()

proc isDark*(mode: ThemeMode): bool =
  case mode
  of tmDark: true
  of tmLight: false
  of tmAuto: systemUsesDark()

proc titleBar*(hwnd: int, dark: bool, captionRgb, textRgb: uint32) =
  discard hwnd; discard dark; discard captionRgb; discard textRgb
