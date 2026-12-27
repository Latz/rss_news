## The translations in ../lang: complete, compiled, and found by the program.
##
## Input:  the texts in the sources, the .po and .mo files in ../lang.
## Output: the test results.
import std/[os, strutils, sets]
import unittest2
import gettext_i18n
import gettext_i18n/po
import ../tools/mklang
import ../../common/src/feedmatrix/[prefs/language, cmdline/cmdline]

useDomain "feedmatrix"

proc key(entry: PoEntry): string =
  ## What identifies a text in a .po file.
  ## Input:  entry: the entry
  ## Output: context and source text
  entry.context & "\4" & entry.singular

proc keys(text: string): HashSet[string] =
  ## The texts of a .po file.
  ## Input:  text: the file's text
  ## Output: their keys
  for entry in parsePo(text): result.incl entry.key

suite "translations":
  test "the template is up to date and every text was found":
    let (pot, warnings) = mklang.collectTexts()
    check warnings.len == 0
    let kept = readFile(PoDir / "feedmatrix.pot")
    check pot.keys - kept.keys == initHashSet[string]() and kept.keys - pot.keys == initHashSet[string]()   # else: nimble lang; line numbers may differ

  test "German is complete, its placeholders fit, its .mo is the compiled .po":
    let german = readFile(PoDir / "feedmatrix-de.po")
    var done: HashSet[string]
    for entry in parsePo(german):
      if "fuzzy" notin entry.flags and entry.translations.len > 0 and "" notin entry.translations: done.incl entry.key
    for entry in parsePo(readFile(PoDir / "feedmatrix.pot")):
      if entry.singular.len > 0:
        checkpoint entry.singular
        check entry.key in done
    check placeholderWarnings(german).len == 0
    check compilePo(german) == readFile(PoDir / "feedmatrix-de.mo")   # else: nimble lang

  test "a file in lang is all a new language needs":
    let dir = getTempDir() / ("feedmatrix_i18n_" & $getCurrentProcessId())
    createDir(dir)
    defer: removeDir(dir)
    copyFile(PoDir / "feedmatrix-de.mo", dir / "feedmatrix-de.mo")
    writeFile(dir / "feedmatrix-fr.mo", compilePo("msgid \"\"\nmsgstr \"Plural-Forms: nplurals=2; plural=n > 1;\\n\"\n\nmsgid \"ALL\"\nmsgstr \"TOUT\"\n"))
    langDir = dir
    registerTextDomain("feedmatrix", dir)
    check languageChoices() == @["auto", "en", "de", "fr"]
    applyLanguage("fr")
    check categoryNames()[0] == "TOUT" and tr("Settings") == "Settings"   # not translated there: the English text
    applyLanguage("de")
    check categoryNames()[0] == "ALLE"
    applyLanguage("de_AT")                                # a region without its own file
    check tr("Settings") == "Einstellungen"
    check trn("$1 day", "$1 days", 1, 1) == "1 Tag" and trn("$1 day", "$1 days", 2, 2) == "2 Tagen"
    applyLanguage("pl")
    check tr("Settings") == "Settings"
    applyLanguage("en")
    check categoryNames() == Categories
