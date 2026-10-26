## The text of the key help (`?`). Plain data, no drawing, so a test can check that every key listed here really does
## something. The help is in German (the program's user reads German); key names stay as they are on the keyboard.

import std/strutils

type
  HelpKind* = enum hkHeading, hkKey, hkNote

  HelpLine* = object
    kind*: HelpKind
    key*: string        ## hkKey: the key(s), e.g. "j / k"
    text*: string

func head(text: string): HelpLine = HelpLine(kind: hkHeading, text: text)
func key(k, text: string): HelpLine = HelpLine(kind: hkKey, key: k, text: text)
func note(text: string): HelpLine = HelpLine(kind: hkNote, text: text)

const
  HelpLeft* = [
    head("LESEN"),
    key("j / k", "eine Zeile nach unten / oben (auch ↓ ↑)"),
    key("PgDn / PgUp", "eine Seite weiter / zurück"),
    key("g / G", "erste / letzte Zeile"),
    key("a", "Zusammenfassung unten einblenden; nochmal a: voller Abstract; Esc schließt"),
    key("Enter", "PDF öffnen (liegt es noch nicht bei dir, wird es erst geladen)"),
    key("v", "PDF im Explorer zeigen"),
    key("q", "Programm beenden"),
    head("SUCHEN UND FILTERN"),
    key("/", "suchen: Wörter tippen, Enter behält den Filter, Esc verwirft ihn, Strg+S behält ihn und beobachtet ihn gleich als Thema"),
    key("c", "Fachgebiet wechseln (cs.SE, cs.CR, ...), nochmal c: weiter, am Ende wieder alle"),
    key("Esc", "alle Filter löschen (Suche, Fachgebiet, Thema)"),
    key("t", "Darstellung wechseln: automatisch (wie Windows) / hell / dunkel"),
    key("f", "Feeds verwalten (eigenes Fenster): Leertaste an/aus, d d löschen, a hinzufügen"),
    note("Die Suche prüft Titel, Autoren, DOI und arXiv-Nummer. Ein Wort passt auch als Wortanfang: " &
         "\"fuzz\" findet \"Fuzzing\". Mehrere Wörter müssen alle vorkommen."),
    head("DIE SPALTEN"),
    key("SCORE", "0 bis 100: wie gut die Arbeit zu deinen Stichwörtern passt (grün ab 70)"),
    key("CAT / ID", "Fachgebiet / arXiv-Nummer oder DOI"),
    key("PDF", "PDF = Datei liegt bei dir, pdf = es gibt nur einen Link, leer = kein Link"),
  ]

  HelpRight* = [
    head("THEMEN BEOBACHTEN"),
    note("So wirst du auf neue Arbeiten zu einem Thema aufmerksam:"),
    key("1.", "/ drücken, das Thema tippen (z. B. memory safety), dann Enter (sonst ist s nur Text)"),
    key("2. s", "die Suche als Thema speichern. Schon vorhandene Treffer gelten als gesehen. Abkürzung: Strg+S gleich in der Eingabe."),
    key("3.", "neue passende Arbeiten bekommen einen gelben Punkt vor dem Titel. Unten steht " &
              "\"watch: 2 new\", der Fenstertitel zeigt es auch, die Taskleiste blinkt."),
    key("w", "Themenfilter: alle beobachteten, dann jedes einzeln, dann aus"),
    key("m", "alles in der Ansicht als gesehen markieren (Punkte weg)"),
    key("s", "bei gewähltem Thema (w): die Suche als weiteren Begriff zum Thema hinzufügen"),
    key("x  x", "gewähltes Thema löschen: zweimal x innerhalb von 5 Sekunden"),
    note("Der Punkt verschwindet auch, sobald du die Arbeit ansiehst (a, Enter oder v)."),
    head("UNTEN IN DER STATUSLEISTE"),
    note("Links: Meldungen oder die Tasten. Rechts: woher die Daten kommen, PDF-Fortschritt, Filter, " &
         "\"watch: n new\" und ganz rechts die Zeile (z. B. 3/140)."),
    head("HILFE"),
    key("?", "diese Hilfe. Eine beliebige Taste oder ein Mausklick schließt sie."),
  ]

func addKeyChars(res: var string, line: HelpLine) =
  if line.kind != hkKey: return
  if line.key == "/":
    res.add '/'
    return
  for tok in line.key.split({' ', '/'}):
    if tok.len == 1 and tok[0] in {'a' .. 'z', 'A' .. 'Z', '?'}: res.add tok

func helpKeyChars*(): string =
  ## Every single-character key the help describes (checked against the key handling by a test).
  for line in HelpLeft: result.addKeyChars line
  for line in HelpRight: result.addKeyChars line
