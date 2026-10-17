# PaperSuite: PaperRadar (Tastatur) und PaperDesk (Maus) als getrennte Programme mit gemeinsamem Grundcode

## Context
Der Nutzer will neben PaperRadar (Tastatur, dichtes Raster, fertig, Commit `3e71192`) eine **zweite App für die Maus**. Mein erster Entwurf
(gemeinsame Datenbank, "Besitzer/Beobachter", Datenbank-Beobachter) war ihm **zu kompliziert**; er wurde komplett zurückgenommen
(`PaperRadar/` ist wieder identisch mit dem Commit, 118 Tests grün, Selbsttest-Fix für die Zeilenzahl behalten). Entschieden:
- **Komplett getrennte Programme, keine gemeinsame Datenbank.** Jedes hat eigene Daten, eigene Themen, eigene Feed-Liste, eigene
  Daemon-App-ID, eigene Einzelstart-Sperre. **Geteilt wird nur Quellcode** in einem `common`-Verzeichnis (der Nutzer erlaubt das ausdrücklich).
- **Gleicher PDF-Ordner** `Documents\PaperVault` (nur Dateien auf der Platte, keine Kopplung der Programme; `vaultDir` in der Konfiguration
  trennt ihn, falls gewünscht). Ein schon vorhandenes PDF wird nicht noch einmal geladen.
- **Umfang der Maus-App: voll** (Themen beobachten, Detailfenster, Filter-Chips, Sortierung, Hilfe), Technik **Direct2D**, Layout **Seitenleiste + Karten**.
- **Ordner:** gemeinsames Hauptverzeichnis **`PaperSuite/`** (Muster im Repo: `MidashiGawa/` und `newsboard/` haben `Windows/` plus `common/` im selben Ordner).

## Ordnerstruktur
```
PaperSuite/
  README.md                 was die Familie ist, wie sich die Programme unterscheiden, was getrennt/gemeinsam ist
  sites.md                  Quellen-Recherche (aus PaperRadar/Windows hierher, gilt für beide)
  common/                   gemeinsamer Quellcode (Nim), eigene nim.cfg + papercommon.nimble + tests/
    src/  types.nim  topics.nim  dates.nim  appinfo.nim  config.nim  ingest.nim  cells.nim  windowing.nim  host.nim
          db/{winsqlite,paper_repo}.nim   engine/{scorer,summarizer,vault,downloader}.nim   gfx/{com,d2d,dwrite}.nim
    tests/ t_scorer t_summarizer t_repo t_vault t_ingest t_topics t_cells (aus PaperRadar/tests verschoben)
  PaperRadar/Windows/       Tastatur-Programm (git mv von PaperRadar/Windows, Historie bleibt)
  PaperDesk/Windows/        Maus-Programm (neu)
```
Pfade in den `nim.cfg`: Programm → `--path:"../../common/src"`, Repo-weites `common/` (feedcore, winhttp, feeddaemonclient) → `../../../common/...`;
`PaperSuite/common/nim.cfg` → `../../common/...`.

## Wie zwei Programme dieselbe Bibliothek nutzen, ohne sich zu stören (`appinfo.nim`)
Alles Programmspezifische kommt aus **einer** kleinen Beschreibung, die jedes Programm beim Start setzt:
`AppInfo{name, dataDirName, daemonAppId, userAgent}` als Modulvariable (nach dem Start nur noch gelesen, auch von Threads).
- PaperRadar: `"PaperRadar"`, Datenordner `%APPDATA%\PaperRadar`, Datenbank `paperradar.db`, Daemon-ID `paperradar`, UA `PaperRadar/0.1`
  → **seine vorhandenen Daten und Pfade bleiben unverändert** (wichtig: die 140+ Papers des Nutzers).
- PaperDesk: `"PaperDesk"`, `%APPDATA%\PaperDesk`, `paperdesk.db`, Daemon-ID `paperdesk`, UA `PaperDesk/0.1`.
`config.appDataDir/dbPath`, `ingest` (Standard-Feeds-Text, UA, `DaemonAppId`) und `downloader` (UA) lesen daraus.
Einzelstart-Sperren heißen je Programm anders (`Local\PaperRadarSingleton`, `Local\PaperDeskSingleton`).
Beim PDF-Laden heißt die Zwischendatei `<Datei>.part<ProzessID>`, falls beide Programme dasselbe Paper gleichzeitig laden.
**Nebenwirkung, die der Nutzer wissen muss:** PaperDesk meldet sich beim Feed-Daemon als **zweite App** `paperdesk` an (eigene Abos); beide
Programme rufen dieselben Feeds also getrennt ab (der Daemon holt jede URL nur einmal).

## Schritte (jeder endet grün; Commit/Push nur auf Wunsch)
1. **Umzug.** `PaperRadar/Windows` → `PaperSuite/PaperRadar/Windows` (`git mv`), `sites.md` → `PaperSuite/sites.md`, gemeinsame Module nach
   `PaperSuite/common/src` (Importe bleiben, weil die relativen Pfade gleich bleiben), reine Hilfen aus `ui/gridmodel.nim` nach
   `cells.nim`/`windowing.nim` (`gridmodel` re-exportiert sie), `ui/win32/*` → `common/src/gfx/`. `appinfo.nim` einführen (PaperRadar-Werte =
   bisherige Werte). Tests der verschobenen Module nach `common/tests`. **Gate:** `nimble test` in `common` und PaperRadar (118 Tests), `--selftest`,
   PaperRadar läuft mit der echten Datenbank (Anzahl Papers vorher/nachher gleich).
2. **Repository-Erweiterungen** (in `common`, mit Tests): `PageQuery.onlyPdf/onlyNew/sort`, `loadPage(..., withGist)`, `categoryCounts`,
   `sourceUrl(p)` (arXiv-Seite, HAL-Seite, DOI, sonst PDF-Link).
3. **`host.nim`** (gemeinsam, **einfach**, ohne Wahl, ohne Beobachter): die schon vorhandene Orchestrierung aus `paperradar.nim` (Daemon-Link,
   eigener Abruf, Download-Batches, Themen-Kopie für den Abruf-Thread, Neu-Bewertung, Feeds-Datei, Abruf bei leerer Datenbank) hinter wenigen
   Rückrufen (`onNewData`, `onReload`, `onChanged`, `onDownload`). PaperRadar nutzt sie danach. **Rein mechanische Verschiebung**, abgesichert durch
   den Selbsttest. *Ausweichplan:* wird das zäh, bekommt PaperDesk eine Kopie dieser ~300 Zeilen statt `host.nim`.
4. **PaperDesk** (`PaperSuite/PaperDesk/Windows`): `src/paperdesk.nim` (Einstieg, Nachrichtenschleife, Selbsttest), `src/desk/model.nim` (rein),
   `src/desk/render.nim` (Direct2D), `src/desk/window.nim` (Win32), `tests/t_deskmodel.nim`, `paperdesk.nimble`, `nim.cfg`, `README.md`.
   - **Seitenleiste (220):** THEMEN ("Alle", "★ Beobachtet", je Thema mit Zahl neuer Treffer, "×" zum Löschen mit Rückfrage) und FACH (Fachgebiete mit Anzahl).
   - **Werkzeugleiste:** Suchfeld (Klick, Tippen, Rück-/Entf-Taste, Pfeile, "×"), Chips **Nur mit PDF**, **Score ≥ 50**, **Nur Neue**,
     Sortierung **Neueste | Beste**, **★ Beobachten** (Suche → Thema, bei gewähltem Thema: weiterer Begriff), **?** (Hilfe-Überlagerung).
   - **Karten** (feste Höhe 132, virtualisiert, Fenster aus 300): Score-Plakette, gelber Punkt + "NEU", Titel (2 Zeilen), Metazeile, Gist als zwei umbrochene
     Zeilen, Schaltflächen **[PDF öffnen]**/**[PDF laden]** · **[Ordner]** · **[Details]**.
   - **Details-Überlagerung rechts (480):** voller Abstract (scrollbar), Autoren, Themen, Vault-Pfad, dieselben Schaltflächen; Klick außerhalb schließt.
   - **Maus:** Klick wählt, Doppelklick öffnet das PDF, **Rechtsklick → natives Menü** (PDF öffnen, Im Ordner zeigen, Details, Als gesehen markieren, Titel
     kopieren, ID/DOI kopieren, Quelle im Browser), Mausrad, **ziehbarer Scrollbalken**, Hand-Cursor, **Hinweiszeile unten** erklärt das Element unter der Maus.
     Tastatur nur Minimum (`Strg+F`, `Esc`, Pfeile/Bild).
   - Wie PaperRadar: Neuzeichnen nur bei Eingabe/Daten, Arbeitsspeicher nach 3 s trimmen, 0 % CPU im Leerlauf, `localPdf`-Logik (Datenbank folgt der Platte),
     Beschriftungen **deutsch**, Code/Dateinamen englisch.
5. **Doku und Gedächtnis:** `PaperSuite/README.md`, README beider Programme, Projektgedächtnis (neue Pfade!).

## Wiederverwendet (nichts davon neu erfunden)
`Canvas`/`fillRound`/`drawText(clip)`/`drawLayout`/`pushClip` (`gfx/d2d.nim`, `gfx/dwrite.nim`), Fenster-/DPI-/Trimm-/`typedText`-Muster aus `ui/viewport.nim`,
Orchestrierung aus `paperradar.nim` (→ `host.nim`), Hit-Test-Muster aus `ReleaseRadar/Windows/src/rr/{view,drawer}.nim`, `windowStart/windowCovers`,
Formatierer `formatDate/idLabel/shortAuthors/pdfLabel/firstCategory`, Themen-API des Repositorys (`addTopic`, `addTermToTopic`, `rematchTopic`,
`markWatchSeen`, `watchSummary`), `PrintWindow`-Screenshots samt Pixelprüfung.

## Prüfung (Ende zu Ende)
- Alle Tests: `common`, PaperRadar, PaperDesk grün; `--selftest` beider Programme; PaperDesk-Selbsttest mit **simulierten Mausnachrichten**
  (`SendMessageW`: `WM_MOUSEMOVE/LBUTTONDOWN/LBUTTONUP/LBUTTONDBLCLK/RBUTTONUP/MOUSEWHEEL`), Shell-Aufrufe nur protokolliert.
- Screenshots nur per `PrintWindow`; **vor dem Ansehen per Pixelstatistik prüfen, dass nur das eigene Fenster drauf ist.**
- Beide Programme **gleichzeitig** gegen getrennte Scratch-Datenordner (`feedDaemon: "never"`): jedes hat seine Datenbank, keins stört das andere;
  0 ms CPU über 30 s im Leerlauf, < 15 MB; Einzelstart-Sperren getrennt.
- Daemon-Test von PaperDesk (zweite App `paperdesk`) **nur mit Zustimmung des Nutzers** und mit Abmelden am Ende; die Registrierung `paperradar` bleibt unberührt.
- Die echte Datenbank des Nutzers nur lesend prüfen (Anzahl Papers, Themen); keine Kopie umbiegen.

## Risiken
- **Umzug:** Das laufende `paperradar.exe` sperrt seine Datei, das Verschieben des Ordners scheitert dann. Der Nutzer muss PaperRadar **vor dem Umzug schließen**;
  danach wird die Datei am neuen Ort neu gebaut und muss von dort gestartet werden (Verknüpfungen anpassen).
- **`appinfo` als Modulvariable:** muss vor jeder Nutzung gesetzt sein; Test, der ein vergessenes Setzen sofort sichtbar macht.
- **`host.nim`-Auslagerung** berührt das fertige PaperRadar → nur mit grünem Selbsttest; Ausweichplan siehe Schritt 3.
- Cold-Start < 30 ms bleibt auf dieser Software-Rendering-Sitzung unerreicht; keine neue Zusage.

## Nicht enthalten
Gemeinsame Daten oder Laufzeit-Kopplung der Programme, Besitzerwahl, Datenbank-Beobachter, Tray-Symbol, Drag-and-Drop, Mehrfachauswahl, Bearbeiten einzelner
Begriffe eines Themas (nur hinzufügen/Thema löschen), Tastaturparität mit PaperRadar, die geparkte KI-Relevanzidee, Commit/Push (nur auf Wunsch).

---

## Stand am Ende des Tages (2026-10-17) und morgen weitermachen
**Freigabe:** Der Nutzer hat diesen Plan **noch nicht zur Umsetzung freigegeben**; er will morgen weitermachen ("Speichere den Plan, ich mache morgen weiter").
Morgen: Plan kurz durchgehen, dann ExitPlanMode bzw. loslegen mit Schritt 1.

**Entschieden (Antworten des Nutzers):** Ordnername **PaperSuite**; **komplett getrennt, keine gemeinsame Datenbank**; gemeinsamer Code in `common` ist erlaubt;
gleicher PDF-Ordner `Documents\PaperVault`; Umfang der Maus-App **voll**; Technik Direct2D; Layout Seitenleiste + Karten.

**Zustand auf der Platte (nichts davon ist committet):**
- `PaperRadar/Windows` ist **identisch mit Commit `3e71192`** bis auf **eine** bewusst behaltene Änderung in `src/paperradar.nim`: der Selbsttest vergleicht die Zeilenzahl
  jetzt mit `fullRows` statt mit dem festen Wert 41 (der Bildschirm ist jetzt 1080p, das Fenster zeigt 50 Zeilen). Geprüft: `nimble test` 118 Tests grün.
- Die frühere gemeinsame Bibliothek `common/Windows/paperlib` und alle `git mv` wurden **vollständig zurückgenommen** (`git restore`, Ordner gelöscht).
  Das gestagte `glassui` des Nutzers im Index ist unberührt (24 Einträge).
- **Reste, die bereinigt werden müssen:** `PaperDesk/Windows/` auf oberster Ebene (ungetrackt) enthält Kopien von `src/{types,topics,dates,config,ingest}.nim`,
  `db/`, `engine/`, `gfx/` und `tests/t_*.nim` aus dem verworfenen "komplett kopieren"-Ansatz sowie ein Leerverzeichnis `src/desk`. Mit der Entscheidung für
  `PaperSuite/common` sind diese Kopien **überflüssig**: löschen und PaperDesk unter `PaperSuite/PaperDesk/Windows` neu anlegen.
- **PaperRadar läuft** (vom Nutzer genutzt, Datei `PaperRadar/Windows/paperradar.exe`, gebaut aus Commit `3e71192`). Vor dem Umzug in Schritt 1 muss der Nutzer es schließen.
- Der Nutzer hat bei Gelegenheit gesagt, mein erster Ansatz sei "zu kompliziert": **einfach halten**, keine Besitzerwahl, kein Datenbank-Beobachter, keine
  Laufzeit-Kopplung. Nützliche Erkenntnis dazu: Windows meldet Dateiänderungen von offenen SQLite-WAL-Dateien nicht zuverlässig, deshalb war der Beobachter ohnehin heikel.

**Gedächtnisnotiz noch zu schreiben** (im Planmodus nicht erlaubt): `paperradar-project.md` um diesen Stand ergänzen (Ordnername PaperSuite, getrennte Programme,
`appinfo`, neue Pfade nach dem Umzug, Hinweis "zu kompliziert" und der Screenshot-Zwischenfall mit dem Browser ist dort bereits vermerkt).
