# Newsboard – Arbeitsprotokoll

Stand: 2026-10-05. Zusammenfassung der Git-Historie vom **03.10. bis 05.10.2026** (49 Commits) plus der noch nicht committeten
Änderungen und der Arbeiten der letzten Sitzung. Die Commits bis `70a96b5` (Grundgerüst, KI-Priorisierung, Cluster, Filter) stammen aus dem
Projektanfang am 03.10.; ab `45fcae4` wurde in Arbeitssitzungen gearbeitet.

## 2026-10-03 (gestern)

### Projektaufbau und KI-Priorisierung (bis `70a96b5`)
- Initial: Nim-Programm für Windows (Win32 + Direct2D/DirectWrite, WinHTTP), ruhiges RSS/Atom-Board mit Hero, Zeilen und Tabs, optional
  mit OpenAI-Bewertung (`ebe61b3`).
- KI bekommt Klickhäufigkeiten je Kategorie/Quelle, nach Aktualität gewichtet, Halbwertszeit 14 Tage (`e396f24`, `6156078`).
- Glas-Oberfläche mit abgerundeten Elementen (`ab13272`).
- Story-Cluster über mehrere Feeds, neutrale KI-Überschriften, optionale Begründung pro Score, Mindest-Score-Filter (`d30ef76`).
- Aktuelle Zeit im Prompt, Abzüge für Clickbait/Meinung, kurze Quellencodes im Prompt (`b98932a`, `2a46c30`).
- Themenvielfalt in den Zeilen, Score-Alterung live (+1 frisch, −2 alt) (`8cbe818`).
- Inhaltstypen (breaking/analysis/roundup/sponsored/standard), Querberichte nur von verschiedenen Verlagen (`7ddfc02`).
- Lokal: Beinahe-Duplikate (Agenturmeldungen) zusammenfassen, Werbung/leere Podcasts/Paywall-Floskeln filtern (`5492603`, `00c17bf`).
- Optionales Clustering über Embeddings, Altersgrenze für die KI (36 h), Teaser-Länge einstellbar, Token-Sparmaßnahmen
  (`21136f9`, `29fdbce`, `9e41a88`, `70a96b5`).

### Arbeitssitzung am 03.10.
- **Lesbarkeit:** lokale Variablen und Parameter im ganzen Quellcode selbsterklärend umbenannt, öffentliche APIs und JSON-Schlüssel
  unverändert (`45fcae4`). `.gitattributes` für LF bei Nim-Quellen (`251f167`).
- **Sticky Hero:** der Hero bleibt mindestens 3 h stehen, außer eine andere Story erreicht Score 10; Einstellungen `heroHoldHours`,
  `heroBreakScore` (`a1498e8`).
- **Hero-Altersabzug:** die Hero-Wahl zieht ab 6 h Alter 0,25 Rangpunkte pro Stunde ab (`HeroAgePenaltyPerHour`, Timeless ausgenommen),
  damit ein ~11 h alter Hero einer frischen Meldung ähnlicher Wertung weicht; Sticky-Logik und Anzeige-Score unverändert.
- **Signale statt Zahlen und Fallback:** Eilmeldung-Badge, „N Quellen“-Pill mit aufklappbarer Quellenliste im Hero, Trend-Pfeil mit
  gespeichertem Score-Verlauf (`trend.json`); heuristischer Fallback-Score (Verlage × Aktualität, Deckel 7), wenn die KI ausfällt
  (`254037c`).
- **Robustes KI-Parsing:** Markdown-Wrapper entfernen, abgeschnittenes JSON retten, Pflichtfelder prüfen (`491064c`).
- **Mehr Text im Hero:** voller Feed-Inhalt (`content:encoded`/Atom `<content>`) als `body`, passend zur Kartenhöhe gekürzt (`636959b`).

## 2026-10-04

- **Hero-Bild:** Bild aus dem Feed (Enclosure, media:*, erstes `<img>`), Download im Hintergrund mit Festplatten-Cache, Dekodierung
  über WIC, Zeichnen als Direct2D-Bitmap-Brush mit runden Ecken (`7c0064c`).
- **Lernen aus Nutzerverhalten:** Rechtsklick „Merken“/„Ausblenden“ (`signals.json`), die KI verdichtet Klicks/Gemerktes/Ausgeblendetes
  zu `boost_topics`/`suppress_topics` (`topics.json`), Anzeige und Reset im Einstellungsfenster (`ec1a503`).
- **Prompts kompakter:** Tabellen statt Aufzählungen, Inline-Key-Values, Schema als Einzeiler; System-Prompt −27 %, Anfrage −31 %;
  verlorene Zeilenumbrüche in den Prompt-Texten behoben (`68ee6ff`).
- **Bild-Fallback von der Webseite:** fehlt das Feed-Bild, wird einmal die Artikelseite geladen (`og:image`, `twitter:image`,
  `image_src`), die URL in `articles.json` gemerkt (`d4910dd`); zeit.de blockt `Newsboard/1.0` (403), deshalb Browser-Präfix im
  User-Agent nur für Seitenabrufe (`e01beb4`).
- **Kleinere exe:** LTO, Section-GC, keine Unwind-Tabellen im `build`-Task, 976 896 → 876 544 Byte (−10 %) (`75c3a2a`).
- **Kategorien von der KI:** keine Kategorien mehr aus `feeds.json`; die KI vergibt und aktualisiert sie, freie Tab-Plätze (max. 8)
  füllt sie automatisch (`categories.json`); im Einstellungsfenster bevorzugte Kategorien (immer vorn, +1 Score) und
  „Kategorien zurücksetzen“ (`6d5f4fe`).
- **Eilmeldung nur bei Score 10** statt 9 (`3715e21`).
- **Zeilen ohne Quellenangaben, dafür Tooltip:** Hover (450 ms) zeigt Quellen-Pills und Kurztext (`6736b8c`); der Tooltip steht immer
  über der Zeile und zeigt das Feed-Bild, falls vorhanden (`a0f80ce`).
- **Hero-Score:** Punkte-Leiste (●●●●●●●●●○) statt „Wichtigkeit n/10“ und ein 2 px Balken am oberen Kartenrand, dessen Breite dem Score
  folgt; blau bis 7, orange ab 8 (`24ad39b`).
- **Trend-Tooltip:** Der steigende Pfeil (▲) erklärt per Tooltip, warum die Story im Trend liegt (`e2d5e91`).
- **„Wichtigkeit“ heißt jetzt „Relevanz“** in den UI-Texten und im Bewertungs-Prompt (`2f8a869`).
- **Lokale Priorisierung unbewerteter Stories:** Interessenprofil und gelerntes Bewertungsmodell (`localrank.nim`) sortieren Artikel,
  die die KI nicht bewertet hat (`7adba1b`). Danach fließen redaktionelle Platzierung und Story-Dynamik in die Reihenfolge ein (`9e30eaa`).
- **Infrastruktur-Tests** (`tests/test_infra.nim`); einstellige Tage mit literalem „GMT“ im Datum werden akzeptiert (`97cbbd5`).
- **Einstellungsfenster geteilt:** schlanker Hauptdialog plus „Erweiterte KI-Einstellungen“ (`6baf41e`); Farbpalette in `ui/palette.nim`
  ausgelagert (`e563292`).
- **Einstellungsfenster im Glas-Stil des Hauptfensters (Dear ImGui)**, `vendor/imgui` eingebunden (`c02bdd2`); Dialoge deckender,
  größere Schrift, bleiben auf ihrem Monitor (`4ccfe7f`).
- **Erweiterte Einstellungen:** Karte „API & Verbindung“ entfernt (`e70e915`).

## 2026-10-05

### Committet
- **Ladebildschirm:** Beim Start erscheint ein Bildschirm mit Branding und sichtbarem Skelett statt eines leeren Fensters (`19f1d1d`).
- **KI-System-Prompt kompakter:** JSON-Feld- und Regelobjekte statt Fließtext (`1abe0ea`).
- **Einstellungen:** Tab „Feeds“ (hinzufügen, entfernen, aktivieren/deaktivieren, umbenennen), erweiterte Einstellungen mit Tabs und ein
  Debug-Fenster (`b280127`).
- **Kategorien:** Listen „Seltener anzeigen“ (-1 Score) und „Ausschließen“ (Kategorien oder Titelwörter, auch von der KI ferngehalten)
  (`52fe57d`).
- **Platzhalter-Texte:** Beschreibungen wie ein wörtliches „None“ werden verworfen (`bec40c2`), ebenso im Artikeltext (`b3bff6f`).
- **Fenstertransparenz:** Schieberegler für die Deckkraft des Hauptfensters (Erweiterte Einstellungen, Tab „Darstellung“) (`fe66dd0`).
- **Farbschema:** Dunkel / Hell / Automatisch (folgt Windows), dazu ein funktionierender heller Dialogstil (`4ee5dad`).

### Noch nicht committet
- **Feed-Prüfung beim Hinzufügen:** Eine neue Adresse wird zuerst abgerufen und geparst und nur bei einem echten RSS-/Atom-Feed
  übernommen. Der Name kommt aus dem Titel des Feeds. Sonst erscheint der Grund in einem neuen Meldungsfenster
  (`ui/messagedialog.nim`). Dazu `feedCheckMessage` in `dialogkit.nim`, Änderungen in `settingsdialog.nim`, neuer Test in
  `tests/test_infra.nim` und ein Absatz in der `README.md`.

### Letzte Sitzung (05.10.)
- **Daten zurückgesetzt:** In `%APPDATA%\newsboard` gelöscht: `articles.json`, `seen.json`, `feedstate.json`, `trend.json`,
  `signals.json`, `topics.json` und der Bild-Cache `images/`. Behalten: `feeds.json`, `settings.json`, `categories.json`,
  `clicks.json`, `usage.json`. Die App lädt dadurch alle Feeds komplett neu.
- **Kategorie-Leiste (`ui/app.nim`, `drawTabs`):** Kategorien werden nicht mehr gezeichnet, wenn sie bis in das Zahnrad reichen würden.
  Abstände verkleinert: Innenabstand der Tabs 26 → 18 px, Textversatz 13 → 9 px, Abstand zwischen Tabs 4 → 2 px.
- **Build:** Release-Build mit den Optionen der `build`-Task in `newsboard.nimble` neu gebaut (`nimble build` erzeugt nur einen
  Debug-Build) und die App gestartet.

## Wichtige Dateien und Datenordner
- Quellcode: `src/newsboard.nim`, `src/newsboard/` (`ai/`, `fetcher/`, `ui/`, `categories.nim`, `trend.nim`, `store.nim`, `config.nim`).
- Tests: `tests/test_core.nim` (zuletzt 111 Tests, alle grün).
- Daten in `%APPDATA%\newsboard\`: `settings.json`, `feeds.json`, `articles.json`, `seen.json`, `feedstate.json`, `clicks.json`,
  `signals.json`, `topics.json`, `categories.json`, `trend.json`, `usage.json`, Ordner `images\`.

## Gut zu wissen
- Release-Build: der Befehl im `build`-Task der `newsboard.nimble` (`nimble build` allein erzeugt nur einen Debug-Build); `newsboard.exe` lässt sich nicht überschreiben,
  solange sie läuft.
- Feeds werden standardmäßig alle 10 Minuten abgefragt, Intervall wächst bei Feeds ohne Neuigkeiten (bis ×8) und bei Fehlern
  (bis 6 h); `refreshMinutes` steht in `settings.json`.
- Ohne KI-Schlüssel gibt es nur den Tab „Alle“ (plus bevorzugte Kategorien) und die lokale Fallback-Sortierung.
- Git braucht auf dem Netzlaufwerk `-c safe.directory=…` (Besitzerprüfung), die globale Konfiguration wurde nicht geändert.

## 2026-10-13 – Aufteilung in common / Windows / Linux, Linux-Version

- **Struktur:** `newsboard/common` (plattformneutral: Modell, Ranking, KI, Speicher, i18n, Board-Ansicht, Controller, Tests, Doku), `Windows/` (Win32, Direct2D, ImGui, WinHTTP) und `Linux/` (GTK 4, Cairo/Pango, GTK-Dialoge, stdhttp, `.desktop`).
- **Schnittstellen:** `platform.nim` (Hooks für Aufwecken der UI, Sprache, Dunkelmodus, `UiEvent`), `controller.nim` (`AppOps` + `runApp`: die frühere `newsboard.nim`), `ui/boardview.nim` (Zustand, Zeichnen gegen ein Canvas-Interface, Treffertests, Menü, Bild-Ergebnisse), `ui/boardtypes.nim` / `themecolors.nim` (Pinsel, Farben), `SettingsServices` in `dialogkit.nim` (Callbacks der Einstellungen).
- **Windows:** `app.nim` nur noch Fenster/Timer/Maus, neu `canvas_d2d.nim` (Direct2D-Primitive, Schriften, Bild-Cache); Typprüfung unter Linux mit `nim check --os:windows` sauber, **nicht gebaut und nicht gestartet**.
- **Linux:** `Linux/src/newsboard/ui/{gtk4,canvas_cairo,app_gtk,dialogs_gtk}.nim`; Daemon-Client `common/Linux/feeddaemonclient` (Unix-Socket, Pull) und HTTP-Backend `common/Linux/stdhttp`. Getestet unter XFCE/X11: Fenster, Tooltips, Kontextmenü, Einstellungen, Feeddaemon, deutsche Oberfläche.
- **Tests:** `test_core` (151), `test_infra` (23), neu `test_boardview` (7, Aufzeichnungs-Canvas) und `test_socket` (Linux-Daemon-Client).
