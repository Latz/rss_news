## Stand-in for ../../../Windows/glass.nim on Wayland: KWin's blur behind the translucent window is the glass.
from std/hashes import hash
import std/os
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

proc mqSetBlur(on: bool): bool {.importcpp: "mq::setBlur(@)", header: glue.}

proc enableBlurBehind*(hwnd: pointer, on = true): bool =
  discard hwnd
  result = mqSetBlur(on)
  ## True, wenn KWin die Anfrage bekommen hat (ohne KWin bleibt das Fenster nur durchscheinend getoent).

proc useDarkTitleBar*(hwnd: pointer) =
  discard hwnd
  ## Das Fenster zeichnet seine Titelleiste selbst.
