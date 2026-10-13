## Writes the translation template lang/newsboard.pot from the source code.
##   nim r tools/mkpot.nim            writes the file
##   nim r tools/mkpot.nim --check    only checks that the file is current (exit code 1 if not)
## Run it from the common/ folder after adding or changing a tr / trf / trn / trc text.

import std/[os, strutils]
import ./i18nextract

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let potPath = root / "lang" / "newsboard.pot"
  let wanted = potText(extractAll(sourceDirs(root)))
  if paramCount() > 0 and paramStr(1) == "--check":
    if not fileExists(potPath) or readFile(potPath).replace("\r\n", "\n") != wanted:
      echo "lang/newsboard.pot is out of date: run `nim r tools/mkpot.nim`"
      quit(1)
    echo "lang/newsboard.pot is current"
  else:
    createDir(root / "lang")
    writeFile(potPath, wanted)
    echo "wrote ", potPath

main()
