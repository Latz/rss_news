# SignalGrid: eingebauter Textleser ("Reader"), Plan für einen ersten Wurf

Status: **zurückgestellt**, nichts davon ist umgesetzt. Es gibt noch keinen Branch `reader`. Stand der Planung: `main` auf `cb82b91`
(2026-10-11). Der Plan ist ein Entwurf, die Aufwandszahlen sind Schätzungen, nicht gemessen.

## Context
Statt den Artikel im externen Browser zu öffnen, soll SignalGrid ihn im Programm als reinen Text zeigen, ähnlich Lynx:
Artikel laden, Hauptinhalt herausziehen, Überschriften/Absätze/Listen/Zitate/Code als Text rendern, Links nummeriert
`[1]`, mit Tastatur scrollen, Links folgen, Enter/`o` öffnet weiterhin den echten Browser. Kein Browser: keine Bilder,
kein JavaScript, keine Formulare, keine Cookies. Aufwand erster Wurf: ca. 2-3 Tage (ein Wurf nur mit Absätzen,
Überschriften und Links eher 2 Tage; Qualität der Hauptinhalt-Erkennung braucht Tests an echten Seiten).

Fertige Systeme (aus dem Kopf, nicht geprüft): lynx/w3m/links/elinks sind eigenständige C-Programme (lynx und elinks GPL),
nicht einbettbar; litehtml (C++, BSD) rendert echte Seiten, bräuchte aber einen Direct2D-Anschluss (Wochen); WebView2 ist ein
vollständiger Browser mit Edge-Laufzeit; Reader-Algorithmen (Readability, trafilatura) gibt es in JS/Python/Go/Rust, nicht in
Nim. Daher: selbst bauen.

Vorhandene Bausteine (gelesen):
- `src/http.nim:71 httpGet(url, etag, lastMod, maxBytes)`: WinHTTP, HTTPS, gzip/deflate, folgt Weiterleitungen; sendet aber
  einen RSS-`Accept`-Header und liefert den Content-Type nicht.
- `src/feedparse.nim:94 decodeEntities*` (HTML-Entities), `latin1ToUtf8` (Z. 82, privat).
- `src/types.nim:49 wrap(s, cols)` (Umbruch nach Runen), `d2d.nim: text/textR/fillRect/hline`, `signalgrid.nim`:
  `panelTitle`, `drawStatus` (Modus-Chip), `openUrl` (Z. 237), `openSel` (Z. 1124), Hintergrund-Thread-Muster
  `aiChan`/`aiMain`/`WmAiDone` (Z. 599-630, 1712). Zeilennummern können sich verschoben haben.
- `common/feedcore/.../htmlsanitize.nim` wirft alle Tags weg und wird von SignalGrid nicht importiert: nicht wiederverwendbar.

## Optional schaltbar (Vorgabe des Nutzers)
- Einstellung `@reader on|off` in `feeds.txt` und Befehl `:reader on|off|status`, **Standard: off**. Gespeichert wie die
  anderen Direktiven (`saveConfig`/`loadConfig`, `readerOn: bool`).
- `off`: Enter/`o` öffnen wie bisher den externen Browser, der Reader ist nur über die Taste `v` erreichbar (explizit, ohne
  Einstellung). `on`: Enter/`o` öffnen den Reader, `O` (Umschalt-o) öffnet immer den externen Browser.
- Im Reader selbst: `o`/Enter-ohne-Zahl öffnet im externen Browser, unabhängig von der Einstellung.
- Alles bleibt in einem Modul (`reader.nim`) plus kleine, klar abgegrenzte Haken in `signalgrid.nim`; ohne Nutzung
  keine Kosten (kein Thread, kein Speicher, Abruf nur auf Tastendruck).

## Schritt 0: Branch
`git -c safe.directory=* switch -c reader` (von `main`), Commits nur dort, kein Merge ohne Freigabe. (Das Repo auf dem
Netzlaufwerk braucht pro Befehl `-c safe.directory=*`, die globale Git-Config nicht ändern.)

## Änderungen
1. `src/http.nim`: `httpGet(..., accept = <bisheriger RSS-Header>)` und neues Feld `HttpRes.contentType`
   (Header `Content-Type`, wie `hdrStr(req, QueryEtag)`). Der Reader ruft mit `accept = "text/html,*/*;q=0.5"`, `maxBytes = 2_000_000`.
2. `src/reader.nim` (neu, rein, ohne GUI, testbar):
   - Typen: `RBlock = (kind: rkHead|rkPara|rkQuote|rkCode|rkItem, text: string, level: int)`, `ReaderDoc = (title, blocks, links)`.
   - `htmlToDoc(html, baseUrl, contentType): ReaderDoc`: Zeichensatz (Content-Type/`<meta charset>`; Latin-1 -> UTF-8
     über exportiertes `latin1ToUtf8`), Tokenizer für Tags/Text (Skript/Style/Kommentare/`noscript`/`svg`/`template` raus),
     Blockbildung an `p, h1-h6, li, blockquote, pre, br, div`, Entities per `decodeEntities`, Links `<a href>` -> `text[n]`
     mit absoluter URL in `links` (nur http/https), `<img>` -> `[img: alt]` oder weglassen.
   - Hauptinhalt: Container `<article>`, sonst `<main>`, sonst `<body>`; darin `nav, header, footer, aside, form, button,
     select` verwerfen; Blöcke mit hoher Link-Dichte (> 60 % Linktext) oder < 25 Zeichen ohne Satzzeichen verwerfen; ist
     das Ergebnis < 200 Zeichen, auf `<body>` ohne Filter zurückfallen.
   - `layout(doc, cols): seq[RLine]`: Umbruch mit `wrap`, Einrückung für Listen (`• `), Zitate (`│ `), Code unverändert
     (Zeilen kürzen), Überschriften fett (`bold`-Flag je Zeile), Leerzeile zwischen Blöcken, am Ende "LINKS" mit `[n] url`.
3. `src/signalgrid.nim`:
   - Zustand: `readerOpen`, `readerUrl`, `readerDoc`, `readerLines` (Cache pro Breite), `readerTop`, `readerStatus`
     (`loading…`/Fehler), `readerStack` (Zurück-Liste), `readerNum` (getippte Linknummer).
   - Laden im Hintergrund-Thread wie `aiMain`: `Channel[ReaderResult]`, `WmReaderDone = WM_APP + 5`, ein Abruf gleichzeitig,
     Render wartet nie auf das Netz.
   - Eingabe: Taste `v` in `normalChar` öffnet die gewählte Meldung im Reader und markiert sie gelesen (`markRead`).
     Bei `readerOpen` gehen Tasten zuerst an den Reader: `j k`/Pfeile (Zeile), Space/`f`/PgDn und `b`/PgUp (Seite),
     `g`/`G` (Anfang/Ende), `Ctrl-d/u`, Zahl + Enter folgt Link `[n]`, `Backspace`/`H` zurück, `o`/`O` öffnet die Seite im
     Browser (`openUrl`), `y` kopiert die URL, `q`/Esc schließt. `Enter` ohne Zahl wie `o`.
   - Zeichnen: bei `readerOpen` ersetzt eine Spalte (max ~100 Zeichen, zentriert) die drei Panes; Kopfzeile per `panelTitle`
     ("READER  host  42%"), Statuszeile mit Chip ` READER ` in `drawStatus`; Layout nur bei Breitenänderung neu (`wrap`-Cache).
   - `openSel`: bei `readerOn` den Reader starten, sonst `openUrl` wie bisher; neue Taste `O` = immer extern.
   - `@reader`/`:reader` laden, speichern, in `runCmd` und `loadConfig` (Muster `:ai min`/`@aiminscore`).
   - Hilfe-Box (`HelpLines`) und README: Tasten `v`, `O`, Befehl `:reader`, Reader-Tasten.
4. `tests/test_reader.nim` (offline, Fixtures als Strings): Artikel mit Navigation/Footer -> nur Inhalt; Überschriften,
   Listen, Zitat, `pre`; Entities und Umlaute; Latin-1-Seite; relative Links -> absolut und Nummerierung; Script/Style/
   Kommentare entfernt; Link-Dichte-Filter; Fallback bei leerem Ergebnis; `layout` bricht nach `cols` um.
5. `tests/reader_live.nim` (wie `fetch_all.nim`): lädt je eine Artikel-URL aus 5-6 Feeds, gibt Titel und die ersten
   Zeilen aus und die Zeichenzahl des Textes, zum Prüfen der Extraktion an echten Seiten.

## Bewusst nicht im ersten Wurf
Bilder, Tabellen (nur als Textzeilen), Formulare, JavaScript-Seiten, Cookies/Paywalls, Suche im Text, gespeicherte
Historie, Textauswahl/Kopieren einzelner Passagen. Seiten, die erst per JavaScript laden, zeigen nur den Teaser: der Reader
sagt das in der Statuszeile ("kaum Text gefunden - o öffnet im Browser").

## Verifikation
- `nim c -r tests/test_reader.nim` und `tests/test_ai.nim`; `nim c tests/reader_live.nim && reader_live` mit echten Feed-Artikeln.
- `:reader on` -> Enter öffnet den Reader, `O` den Browser; `:reader off` (Standard) -> Enter öffnet den Browser, `v` den
  Reader; Einstellung bleibt nach Neustart (`@reader` in `feeds.txt`).
- Bauen (SignalGrid vorher beenden, sonst `Permission denied` auf `build/signalgrid.exe`), im Programm: `v` auf einer Meldung
  -> Text erscheint, Scrollen, `3` `Enter` folgt Link 3, `Backspace` zurück, `o` öffnet den Browser, `q` kehrt zur Liste
  zurück; Fenster in der Größe ändern -> Umbruch passt sich an.
- Commit auf Branch `reader`; `main` bleibt unberührt.

## Weitermachen
Zum Wiederaufnehmen genügt "Reader weiter": zuerst Branch `reader` anlegen, dann die Änderungen in der Reihenfolge 1 (http),
2 (reader.nim + Tests), 3 (GUI) umsetzen.
