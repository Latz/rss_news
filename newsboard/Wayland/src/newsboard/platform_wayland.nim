## Where the Wayland version looks for extra translations (the same places as the GTK version).
import std/[os, strutils]

proc langDirs*(): seq[string] =
  ## Next to the program, then the installed copies (XDG_DATA_DIRS/newsboard/lang, /usr/share/newsboard/lang).
  result.add getAppDir() / "lang"
  for dir in getEnv("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(':'):
    if dir.len > 0: result.add dir / "newsboard" / "lang"
