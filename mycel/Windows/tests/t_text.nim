import std/[strutils]
import unittest2
import ../[textfield, textutil]

suite "Textwerkzeuge":
  test "Erste Saetze":
    let t = "Der Bundestag hat den Haushalt beschlossen. Dr. Meier sagte z. B. nichts dazu. Es gab 3 Gegenstimmen! Danach ging man auseinander."
    check firstSentences(t, 1) == "Der Bundestag hat den Haushalt beschlossen."
    check firstSentences(t, 2) == "Der Bundestag hat den Haushalt beschlossen. Dr. Meier sagte z. B. nichts dazu."
    check firstSentences(t, 3).endsWith("Gegenstimmen!")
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
    var f: TextField
    f.insert("Größe")
    check f.text == "Größe" and f.caret == f.text.len
    f.moveLeft()
    f.backspace()          # loescht das 'ß'
    check f.text == "Grõe".replace("õ", "ö") or f.text == "Gröe"
    f.home()
    f.deleteForward()
    check f.text == "röe"
    f.endOfLine()
    f.insert("!")
    check f.text == "röe!"

  test "Steuerzeichen werden bereinigt":
    var f: TextField
    f.insert("a\tb\r\nc\x01")
    check f.text == "a b  c"

  test "Grenzen":
    var f: TextField
    f.backspace()
    f.deleteForward()
    f.moveLeft()
    f.moveRight()
    check f.text == "" and f.caret == 0
    f.setText("äb")
    f.home(); f.moveRight()
    check f.caret == 2
    check f.beforeCaret == "ä"
