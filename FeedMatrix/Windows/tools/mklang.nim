## `nimble lang`: collects the translatable texts into lang/feedmatrix.pot and compiles every lang/*.po to the .mo file
## the program reads. i18n_tool does the same for a single source directory; FeedMatrix's texts are in two.
##
## Input:  the sources of Windows/src and common/src, lang/*.po.
## Output: lang/feedmatrix.pot and lang/*.mo; warnings about texts and placeholders on the console.
import std/os
import gettext_i18n/[extract, po]

const
  WindowsDir = currentSourcePath.parentDir.parentDir
  PoDir* = WindowsDir / "lang"
  SourceDirs = [WindowsDir / "src", WindowsDir.parentDir / "common" / "src"]

proc collectTexts*(): tuple[pot: string, warnings: seq[string]] =
  ## Collects the translatable texts of the sources.
  ## Input:  none (SourceDirs)
  ## Output: pot: the text of feedmatrix.pot; warnings: texts that could not be taken
  var extractor = Extractor(domain: "feedmatrix")
  for dir in SourceDirs: extractor.extractDir(dir)
  (extractor.toPot, extractor.warnings)

when isMainModule:
  let (pot, warnings) = collectTexts()
  for warning in warnings: echo "warning: ", warning
  writeFile(PoDir / "feedmatrix.pot", pot)
  for path in walkFiles(PoDir / "*.po"):
    for warning in placeholderWarnings(readFile(path)): echo "warning: ", path.extractFilename, ": ", warning
    compilePoFile(path, path.changeFileExt("mo"))
    echo path.extractFilename, " -> ", path.changeFileExt("mo").extractFilename
