## Writes the translation template lang/midashigawa.pot from the source code.
##   nim r tools/mkpot.nim            writes the file
##   nim r tools/mkpot.nim --check    only checks that the file is current (exit code 1 if not)
## Run it from the Windows/ folder after adding or changing a tr / trf / trn / trc text.

import std/[os, strutils]
import ./i18nextract

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let potPath = root / "lang" / "midashigawa.pot"
  let wanted = potText(extractAll(root / "src"))
  if paramCount() > 0 and paramStr(1) == "--check":
    if not fileExists(potPath) or readFile(potPath).replace("\r\n", "\n") != wanted:
      echo "lang/midashigawa.pot is out of date: run `nim r tools/mkpot.nim`"
      quit(1)
    echo "lang/midashigawa.pot is current"
  else:
    createDir(root / "lang")
    writeFile(potPath, wanted)
    echo "wrote ", potPath

main()
