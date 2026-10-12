## Translation system: the .po parser, plural rules, language matching, and the shipped catalogues
## (every text of the program has a German translation, the template is current).

import std/[os, strutils, sequtils]
import unittest2
import ../src/midashigawa/i18n
import ../tools/i18nextract

const Root = currentSourcePath().parentDir.parentDir

suite "i18n":
  setup:
    initLanguages("en")

  test "English is the source text":
    check tr("Quit") == "Quit"
    check trf("Found {0} of {1}", 2, 5) == "Found 2 of 5"
    check trn("{0} feed", "{0} feeds", 1) == "1 feed"
    check trn("{0} feed", "{0} feeds", 3) == "3 feeds"

  test "German is built in":
    initLanguages("de")
    check currentCode() == "de"
    check tr("Quit") == "Beenden"
    check trn("{0} feed imported", "{0} feeds imported", 1) == "1 Feed importiert"
    check trn("{0} feed imported", "{0} feeds imported", 2) == "2 Feeds importiert"
    check tr("A text nobody translated") == "A text nobody translated"
    check decimalSeparator() == ","

  test "auto follows the system language":
    setLanguage("auto", "de-AT")
    check currentCode() == "de"
    setLanguage("auto", "fr-FR")
    check currentCode() == "en"
    setLanguage("xx", "de-DE")           # unknown code: like auto
    check currentCode() == "de"

  test "parsePo":
    let catalog = parsePo("""
msgid ""
msgstr ""
"Language: fr\n"
"X-Language-Name: Français\n"

msgid "One"
msgstr "Un"

#, fuzzy
msgid "Two"
msgstr "Deux"

msgid "Three"
msgstr ""

msgctxt "ai"
msgid "Time"
msgstr "Heure"
""")
    check catalog.code == "fr" and catalog.name == "Français"
    check catalog.translated("One") and not catalog.translated("Two") and not catalog.translated("Three")
    check catalog.translated("Time", "ai")

  test "plural rules":
    check pluralIndex("n != 1", 1) == 0 and pluralIndex("n != 1", 2) == 1
    check pluralIndex("n > 1", 0) == 0 and pluralIndex("n > 1", 2) == 1
    check pluralIndex("0", 5) == 0
    check pluralIndex("n%10==1 && n%100!=11 ? 0 : 1", 21) == 0
    check pluralIndex("garbage ((", 1) == 0

  test "matchLanguage":
    check matchLanguage("de-AT", @["de", "en"]) == "de"
    check matchLanguage("pt-PT", @["pt-BR", "en"]) == "pt-BR"
    check matchLanguage("ja-JP", @["de", "en"]) == "en"

  test "language files next to the exe replace or add languages":
    let dir = getTempDir() / "midashigawa_i18n_test"
    createDir(dir)
    defer: removeDir(dir)
    writeFile(dir / "fr.po", "msgid \"\"\nmsgstr \"\"\n\"X-Language-Name: Français\\n\"\n\nmsgid \"Quit\"\nmsgstr \"Quitter\"\n")
    writeFile(dir / "de.po", "msgid \"\"\nmsgstr \"\"\n\"X-Language-Name: Deutsch\\n\"\n\nmsgid \"Quit\"\nmsgstr \"Ende\"\n")
    initLanguages("fr", @[dir])
    check tr("Quit") == "Quitter"
    check languageChoices().anyIt(it.code == "fr")
    initLanguages("de", @[dir])
    check tr("Quit") == "Ende"

suite "translation files":
  let messages = extractAll(Root / "src")

  test "every text of the program is translated into German":
    initLanguages("de")
    let german = parsePo(readFile(Root / "lang" / "de.po"), "de")
    var missing: seq[string]
    for message in messages:
      if not german.translated(message.msgid, message.context): missing.add(message.msgid)
    check missing == newSeq[string]()

  test "de.po has no leftovers":
    let german = parsePo(readFile(Root / "lang" / "de.po"), "de")
    let used = messages.mapIt((if it.context.len > 0: it.context & ContextSeparator & it.msgid else: it.msgid))
    check german.keys.filterIt(it notin used) == newSeq[string]()

  test "the template is current":
    check readFile(Root / "lang" / "midashigawa.pot").replace("\r\n", "\n") == potText(messages)
