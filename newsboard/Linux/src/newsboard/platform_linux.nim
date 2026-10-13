## Linux-specific helpers of the entry point: where the program looks for its data.
import std/strutils
import std/os

proc langDirs*(): seq[string] =
  ## Extra translation folders besides the user's own (newsboard/lang in the data folder): next to the program,
  ## then the installed copies (XDG_DATA_DIRS/newsboard/lang, /usr/share/newsboard/lang).
  result.add getAppDir() / "lang"
  for dir in getEnv("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(':'):
    if dir.len > 0: result.add dir / "newsboard" / "lang"
