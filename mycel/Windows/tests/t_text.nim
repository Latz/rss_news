import std/[strutils]
import unittest2
import ../[textfield, textutil]

suite "Textwerkzeuge":
  test "Erste Saetze":
    let sample = "Der Bundestag hat den Haushalt beschlossen. Dr. Meier sagte z. B. nichts dazu. Es gab 3 Gegenstimmen! Danach ging man auseinander."
    check firstSentences(sample, 1) == "Der Bundestag hat den Haushalt beschlossen."
    check firstSentences(sample, 2) == "Der Bundestag hat den Haushalt beschlossen. Dr. Meier sagte z. B. nichts dazu."
    check firstSentences(sample, 3).endsWith("Gegenstimmen!")
    check firstSentences("Nur ein Satz ohne Punkt", 3) == "Nur ein Satz ohne Punkt"
    check firstSentences("", 3) == ""
    check firstSentences("Frage? Antwort.", 1) == "Frage?"

  test "Suchbegriffe":
    let tok = queryTokens("  Haushalt  BUNDESTAG ")
    check tok == @["haushalt", "bundestag"]
    check matchesQuery("bundestag beschließt haushalt", tok)
    check not matchesQuery("bundestag beschließt etat", tok)
    check not matchesQuery("irgendwas", @[])

  test "Kuerzen und Hostname":
    check truncateChars("Größenvergleich", 5) == "Größe..."
    check truncateChars("kurz", 10) == "kurz"
    check hostOf("https://www.heise.de/rss/atom.xml?x=1") == "heise.de"
    check hostOf("http://newsfeed.zeit.de/index") == "newsfeed.zeit.de"

  test "Zeitstempel":
    check formatStamp(1136210645, useUtc = true) == "02.01. 14:04"

suite "Texteingabefeld":
  test "Einfuegen, Caret und Loeschen mit Umlauten":
    var field: TextField
    field.insert("Größe")
    check field.text == "Größe" and field.caret == field.text.len
    field.moveLeft()
    field.backspace()          # loescht das 'ß'
    check field.text == "Grõe".replace("õ", "ö") or field.text == "Gröe"
    field.home()
    field.deleteForward()
    check field.text == "röe"
    field.endOfLine()
    field.insert("!")
    check field.text == "röe!"

  test "Steuerzeichen werden bereinigt":
    var field: TextField
    field.insert("a\tb\r\nc\x01")
    check field.text == "a b  c"

  test "Grenzen":
    var field: TextField
    field.backspace()
    field.deleteForward()
    field.moveLeft()
    field.moveRight()
    check field.text == "" and field.caret == 0
    field.setText("äb")
    field.home(); field.moveRight()
    check field.caret == 2
    check field.beforeCaret == "ä"
