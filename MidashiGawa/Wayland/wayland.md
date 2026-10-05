# Von DesktopTicker zu Midashigawa — was seit dem 12. September auf der Windows-Seite passiert ist

Dieses Dokument fasst die gesamte Entwicklungsgeschichte des Windows-Projekts (`Z:\coding\MidashiGawa\Windows`) seit dem allerersten Commit am 12.09.2026 zusammen — also praktisch die komplette Historie, denn `83c1b7d` *ist* der Initial-Commit. Der Wayland-Zweig (`Z:\coding\MidashiGawa\Wayland`) steht dagegen noch ungefähr auf dem Stand dieses Initial-Commits: Paketname `desktopticker`, ein `tray.nim`, ein monolithisches `tickerwindow.nim`, keine `fetcher/`- oder `dialogs/`-Aufteilung, keine Tests. Der Zweck dieses Essays ist, die komplette Reise nachvollziehbar zu machen, damit die gleichen Schritte (angepasst an Wayland/KWin/Qt statt Win32/GDI+/Direct2D) dort nachgezogen werden können.

Insgesamt sind es 83 Commits über elf Tage (12.–22. September), die sich in acht große Phasen gliedern lassen:

1. Politur des Ur-Zustands (12. September)
2. Drag- und Rendering-Bugs der ersten Stunde (13.–15. September)
3. Fundament-Härtung: Crashes, Performance, Umbenennung (14.–15. September)
4. Code-Aufräumen und erste Dokumentation (16. September)
5. UI-Feinschliff nach einer Pause (21. September, Vormittag)
6. Der große Sprung: Direct2D/DirectComposition-Renderer (21. September)
7. Feature-Ausbau: Themes, Netzwerk, Feed-Verwaltung, Tests (21. September)
8. Politur und neue Features auf stabilem Fundament (22. September)

## Phase 1 — Der Ausgangspunkt (12. September)

Der Initial-Commit (`83c1b7d`) beschreibt bereits die Grundarchitektur, die bis heute (mit Ausnahme des Renderers) trägt: ein rahmenloses, geschichtetes Fenster (*layered window*), das RSS-Schlagzeilen scrollt. WinHTTP holt die Feeds, ein eigener Rendering-Thread synchronisiert sich über `DwmFlush()` auf den Bildschirm-Refresh, GDI+ zeichnet in eine persistente 32-Bit-DIB, die per `UpdateLayeredWindow` angezeigt wird. Ein Einstellungsdialog mit Opacity-Regler (Live-Vorschau), Apply-Button und ein Tray-Menü mit „Restart" rundeten den ersten Wurf ab.

Direkt danach folgten kleine, aber wichtige Politur-Commits:

- **`9962dd2`** ersetzte die getrennten Textfelder für Schriftart und -größe durch einen einzigen „Choose Font…"-Button, der den nativen Win32-`ChooseFontW()`-Dialog öffnet. Das ist ein wiederkehrendes Muster im ganzen Projekt: wo immer möglich, native Systemdialoge statt eigener UI verwenden.
- **`bed7d60`** verkleinerte den Radius des Trenn-Punktes zwischen Schlagzeilen und den Abstand drumherum, damit die Schlagzeilen dichter beieinanderstehen.
- **`fb6e9c2`** brachte `build-dev.bat` (ohne Optimierung, lokaler Nimcache für schnelle Iteration) und `build-release.bat` (`-d:release --opt:size`).
- **`99acb1c`** fixte die Trennerabstände endgültig (Punktradius 2px, Gesamtbreite 10px, 3px auf jeder Seite, 1px Verschiebung wegen der Font-Right-Side-Bearing) und unterdrückte den Tooltip, wenn der Mauszeiger über dem Hamburger-Icon steht.

## Phase 2 — Die ersten großen Drag- und Rendering-Bugs (13.–15. September)

Sobald das Fenster in der Praxis benutzt wurde, tauchten die klassischen Win32-Fallstricke auf, die typisch für layered, frameless Windows sind:

- **`df6f89f`** (13.9.) behob ein Einfrieren des Tickers und ein „Zurückschnappen" der Fensterposition nach dem Ziehen. Ursache: Nach einem Drag über `WM_NCLBUTTONDOWN` + `HTCAPTION` liefert Windows nie ein `WM_LBUTTONUP` (es wird vom OS-eigenen modalen Loop verschluckt), sodass die Flags `dragging`/`hoverPaused` nie zurückgesetzt wurden. Fix: Reset an zwei Stellen — direkt nach `SendMessageW` in `WM_MOUSEMOVE` und in `WM_EXITSIZEMOVE`. Das Positions-Zurückschnappen war ein Race, weil `renderFrame` eine zwischengespeicherte `wndX/wndY` benutzte, die zwischen `WM_MOVE`-Dispatches veraltet sein konnte — behoben durch `GetWindowRect` auf jedem Frame.
- **`24e295e`** (13.9.) fixte einen zweiten, subtileren Race: Ein live berechnetes `pptDst` bei jedem `UpdateLayeredWindow`-Aufruf (60fps) konkurrierte mit dem OS-Drag-Loop um die Fensterposition — Ergebnis waren spontane `WM_MOUSELEAVE`-Events, die das Hover-Tracking kaputtmachten (Hamburger-Icon unsichtbar/nicht klickbar). Fix: `pptDst` nur beim allerersten Aufruf übergeben, danach immer `nil`.
- **`b2911ff`**/**`9c471e6`** (14.9.) — ein gescheiterter Versuch, Dark Mode in den Einstellungsdialog zu bringen (WM_CTLCOLOR-Ansatz, `SetWindowTheme`, `AllowDarkModeForWindow`, Owner-Draw, Subclassing — alles ohne Erfolg auf Win10 22H2) wurde wieder zurückgerollt, um den einfachen Dialog stabil zu halten. **Lehre für Wayland**: Dark Mode kam erst viel später zurück (siehe Phase 7), diesmal erfolgreich, weil auf einer robusteren Grundlage aufgebaut.
- **`a96d0c4`** zeigte erstmals die Zeit seit dem Hinzufügen einer Schlagzeile in Klammern an und sorgte dafür, dass `seen.json` auch beim Beenden/Neustart zuverlässig geschrieben wird.

## Phase 3 — Fundament-Härtung: Fetcher, Crashes, Performance, Rename (14.–15. September)

Das war die Phase, in der aus einem Prototyp ein robustes Programm wurde.

**Test-Infrastruktur (`021296a`)**: Eine Unit-Test-Suite mit `std/unittest` für alle reinen Logikmodule (model, feedparse, config, tickerlayout, sowie das Datumsparsen/Sortieren/Feed-Body-Parsing des Fetchers). Dafür mussten `parsePublished`/`newestFirst`/`parseFeedBody` aus dem Fetcher exportiert werden. Ausführung über `nimble test`. Dieses Muster — Logik testbar machen, indem private Hilfsfunktionen exportiert und von der UI getrennt werden — zieht sich durch das ganze Projekt.

**Fetcher-Robustheit (`f2d71f9`)**: Der bis dahin naive Fetcher bekam:
- ETag/Last-Modified-basierte Conditional Requests mit 304-Kurzschluss
- pro-Feed adaptives Polling/Backoff, `Retry-After`-Handling, Deaktivierung eines Feeds nach wiederholten 404/410 (manuelles „Refresh" umgeht das immer)
- gzip/deflate/brotli-Dekompression und Zeichensatz-Erkennung mit Transcoding nach UTF-8
- Dedup über `<guid>`/`<id>`, Klartext-Sanitisierung von Titeln/Zusammenfassungen
- eine neue `feedstate.json`, die pro-Feed-Cache/Backoff-Zustand persistiert (analog zu `seen.json`)

**Kritischer Crash-Fix (`93eadbd`)**: Ein numerischer HTML-Entity-Codepoint (z.B. `&#9999999999;` aus kaputten Feeds) wurde ungeprüft in eine `Rune` konvertiert und löste einen nicht abfangbaren `RangeDefect` aus, der den ganzen Prozess lautlos tötete. Fix: Bounds-Check vor der Konvertierung, auch in `charset.nim`. Außerdem fehlte eine `desktopticker.nim.cfg` mit `-app:gui`, wodurch `nimble build` fälschlich mit Konsolen-Subsystem linkte — ein störendes Konsolenfenster poppte neben dem Ticker auf.

**Debug-Fenster statt Tray-Restart (`f0955a6`)**: Der „Restart"-Tray-Eintrag (mit Relaunch-Prozess-Logik) wich einem live aktualisierenden, größenveränderbaren Debug-Fenster, das pro Feed Fetch-Status, nächste Prüfzeit und durch das Alterslimit unterdrückte Schlagzeilen zeigt. Ein optionales Kästchen (nur nach explizitem Apply wirksam) listet zusätzlich die Restzeit bis zur Unterdrückung jeder aktiven Schlagzeile. Das Fenster aktualisiert sich automatisch bei Feed-Polls und Settings-Speicherungen, ohne die Scroll-Position des Lesers zu verlieren.

**Aufräumen von Optionen**: `8c65d85` machte die Anzeige der Hinzufügezeit zu einer Opt-out-Checkbox und entfernte das (durch Fenster-Ziehen ohnehin redundante) „Window width"-Feld. `6e1f614` entfernte „Click-through" komplett, weil es in der Praxis verwirrend war (kein Weg zurück ins Menü außer manuellem Editieren von `config.json`).

**Tray-Icon-Entfernung (`eb1fafb`)**: Da das Hamburger-Menü dasselbe Popup-Menü öffnet, wurde das System-Tray-Icon komplett entfernt (Shell_NotifyIcon-Logik, TaskbarCreated-Handling raus), das gemeinsame Menü zog nach `popupmenu.nim`. Gleichzeitig wurden Fenster-Lifecycle-Meldungen (`WM_CLOSE`/`QUERYENDSESSION`/`ENDSESSION`/`DESTROY`) in ein `diag.log` protokolliert, um ein unerklärliches Beenden aufzuspüren — das dann in `c49dcac` seine wahre Ursache fand.

**Performance-Durchbruch (`17c0c39`, `d0004b8`, `f933db0`)**: Diese drei Commits senkten die CPU-Last drastisch:
- Nur rendern, während gescrollt wird oder sich der Zustand ändert (Leerlauf von ~2,4% auf 0% eines Kerns), Fallback auf Sleep bei fehlgeschlagenem `DwmFlush`. UTF-16-Text und Segment-Keys werden gecacht, Messungen laufen außerhalb des Segment-Locks mit geklonten GDI+-Objekten. Fetching nutzt eine WinHTTP-Session pro Worker, bis zu vier Hosts parallel, benachrichtigt das Fenster per gepostete Message statt 50ms-Polling.
- Segmente werden einmal in einen Pixel-Streifen gerastert (4096px-DIB-Kacheln); jeder Frame kopiert nur den sichtbaren Ausschnitt und blendet Nachbarpixel für sub-Pixel-glattes Scrollen. Der Streifen wird nur bei tatsächlichen Änderungen neu aufgebaut. Scrolling-CPU sank von ~5,6% auf ~3–4%.
- Settings-Apply rasterte vorher immer den ganzen Streifen neu und fetchte immer alle Feeds neu (was den Scroll zurücksetzte). Jetzt greifen nur geänderte Einstellungen, die Rasterung läuft auf dem UI-Thread mit geklonten Objekten und wird unter Lock getauscht; die Schlagzeile am linken Rand behält ihre Position. Frame-Zeiten rund um Apply fielen von 19–31ms auf 2–5ms.

**Der Heap-Corruption-Bug (`c49dcac`)**: Das war die Wurzelursache des „unerklärlichen Beendens": Nim ORCs Allokator bindet jeden Block an den allozierenden Thread und hält (unter MinGW) den Allokator-Zustand dieses Threads in emutls-Speicher, der beim Thread-Ende freigegeben wird. Da Fetch-Threads Ergebnisse über einen `Channel` senden und dann enden, schrieb der Empfänger beim Freigeben in bereits freigegebenen Heap-Speicher. `-d:useMalloc` hat keinen Pro-Thread-Owner mehr; Startup-Crashes fielen von 4/6 auf 0/16. **Das ist der wichtigste Einzelfund der ganzen Historie** und dürfte für Wayland (falls dort dieselbe Thread/Channel-Architektur verwendet wird) genauso relevant sein.

**`e3bcd53`**: `seen.json` wurde auf die 500 zuletzt gesehenen Einträge getrimmt — dadurch konnte eine langlebige Schlagzeile herausfallen und nach einem Neustart als „neu" wiederkommen. Fix: Einträge aktuell gelisteter Schlagzeilen werden immer behalten. Außerdem: der erste Fetch nach dem Start sendet kein `If-None-Match`/`If-Modified-Since` mehr, sonst blieb ein Feed bei einer 304-Antwort leer, obwohl noch nichts im Speicher gecacht war.

**Umbenennung (`9cb7ce5`)**: DesktopTicker wurde zu **Midashigawa** — Paket/Modul, Quellverzeichnis, Build-Outputs, Fensterklassennamen und alle sichtbaren Strings (Fenster-/Dialogtitel, User-Agent). `migrateConfigDir()` übernimmt bestehende AppData-Configs von `desktopticker` nach `midashigawa` beim ersten Start, statt sie stillschweigend zurückzusetzen. Gleichzeitig bekam das Ticker-Fenster echte Pro-Pixel-Hintergrundtransparenz über `AC_SRC_ALPHA`, die nur den Hintergrund ausblendet, nicht Text/Trenner.

**`af555b7`**: Der Trenn-Punkt und das Feed-Titel-Präfix erben nicht mehr die „neu"-Farbe (hellrot) der Schlagzeile — ein eigener `segAccentBrush` überspringt den „neu"-Fall.

## Phase 4 — Code-Aufräumen und Dokumentation (16. September)

Nach der Stabilisierung folgte eine reine Refactoring-Session, die für Wayland besonders relevant ist, weil sie die **Zielstruktur des Codebase** definiert:

- **`9189751`**: Tooltip bleibt am Bildschirmrand sichtbar (klappt nach oben, wenn unten kein Platz ist, und umgekehrt; horizontale Begrenzung auf den Arbeitsbereich).
- **`41bc63d`**: `tickerwindow.nim` war auf 1127 Zeilen angewachsen und mischte Fenster-/Render-Zustand, Font-Aufbau, Text-Segment-Layout, GDI+-Rasterung, Tooltip-Popup, Message-Loop und öffentliche API. Aufgeteilt in ein `tickerwindow/`-Modulverzeichnis mit `state`, `render`, `segments`, `fonts`, `tooltip`, `wndproc` — einseitige Abhängigkeitsordnung, keine Importzyklen. `tickerwindow.nim` selbst enthält nur noch die öffentliche API und Re-Exports. Reine Verschiebung, kein Verhaltensunterschied.
- **`00fc7da`**: `fetcher.nim` → `fetcher.nim` + `fetcher/{feedbody,fetchschedule}.nim`; `config.nim` → `config.nim` + `config/{seenstore,feedstatestore}.nim` — dasselbe Facade-Muster wie bei `tickerwindow/`. `wincontrols.nim` als gemeinsame Win32-Dialog-Hilfsfunktionen extrahiert (dedupliziert `getCheckBox` aus dem Debug-Dialog). `winhttp.nim` nutzt jetzt `winim/inc/winhttp` statt eigener FFI-Deklarationen — **wichtiger Punkt**: wo eine bereits vorhandene Abhängigkeit (hier `winim`) die gleiche Funktionalität bietet, wurde eigener Code entfernt.
- **`e2ef5a6`**: Alle Fetcher-exklusiven Dateien (`winhttp.nim`, `charset.nim`, `compression.nim`, `feedparse.nim`, `htmlsanitize.nim`) wanderten unter `fetcher/`. `model.nim` und `tickerlayout.nim` blieben oben, weil sie breiter im Projekt genutzt werden.
- **`c25411b`**: Win32-Dialog-/Menü-Dateien (`settingsdialog.nim`, `debugdialog.nim`, `popupmenu.nim`, `wincontrols.nim`) wanderten nach `dialogs/`.
- **`3c1b57a`**: totes Ungenutztes entfernt (`WND_ALPHA_DEFAULT`, `TIMER_SCROLL`, unbenutztes `std/os`-Import).
- **`e3f3c55`**: README (Projektübersicht, Features, Build-Anleitung) und MANUAL (Alltagsnutzung: Hamburger-Menü, jedes Settings-Feld, Debug-Fenster, Datenorte, Troubleshooting).
- **`b44baa8`**: Der Move-Cursor während des Ziehens wird jetzt korrekt angezeigt — `WM_SETCURSOR` allein reicht nicht, weil Windows' nativer Titelleisten-Drag-Loop (getriggert über den `HTCAPTION`-Trick für das rahmenlose Fenster) während des Drags nie erneut `WM_SETCURSOR` verschickt. Fix: `IDC_SIZEALL` einmalig direkt vor dem Drag setzen.

**Ergebnis-Struktur am 16.9.**: `src/midashigawa/{model.nim, tickerlayout.nim, fetcher.nim, config.nim, fetcher/, config/, dialogs/, tickerwindow/}`. Das ist die Zielstruktur, an der sich Wayland orientieren sollte — natürlich mit Qt/KWin-Äquivalenten statt Win32-Dialogen.

## Phase 5 — UI-Feinschliff nach der Pause (21. September, vormittags)

Nach fünf Tagen Pause ging es mit kleinen, gezielten Bugfixes weiter:

- **`5177e6c`**: Der modale Move-Loop verschluckt das ausstehende `WM_MOUSELEAVE`, wodurch Hover-Zustand nach dem Ziehen hängen blieb und Scrollen/Hamburger-Menü aufhörten zu funktionieren — erneutes „Bewaffnen" des Mouse-Leave-Trackings.
- **`c522702`**: Der Trenn-Punkt wurde mit `AntiAliasGridFit` gemessen, was jede Schlagzeile 13–28px breiter maß als gezeichnet — Messung und Zeichnung jetzt konsistent mit `AntiAlias`.
- **`4e4f35c`**, **`f361199`**, **`803acb9`**, **`ac0f183`**, **`c63773f`**: eine Serie kleiner Debug-Fenster- und Drag-Fixes (immer ans Ende scrollen, Move-Cursor schon bei Press-and-Hold statt erst bei Bewegung, Refresh/Apply im Debug-Fenster entfernt zugunsten sofortiger Anwendung, Ziehen per manueller Maus-Capture statt modalem System-Loop, Fenstergröße persistiert).
- **`6be75ec`**: Option, die Publish-Zeit statt der Hinzufügezeit anzuzeigen (Fallback auf First-Seen, wenn kein parsbares Publish-Datum vorliegt).
- **`d61ec35`**: Diesmal **erfolgreicher** Dark-Mode-Versuch für Settings/Debug-Fenster — folgt dem Windows-App-Mode-Setting (dunkle Titelleiste, `DarkMode_Explorer`-Control-Themes, `WM_CTLCOLOR`-Painting, Live-Umschalten via `WM_SETTINGCHANGE`).
- **`ebb7aa2`**: Dark Mode auch fürs Hamburger-Popup-Menü (uxtheme `SetPreferredAppMode`/`FlushMenuThemes`) und den Font-Chooser (`CF_ENABLEHOOK`, `DarkMode_CFD`-Comboboxen, Owner-Draw-Listeneinträge).
- **`ad38c96`**: „Save Position"-Menüeintrag entfernt (Ziehen/Resizen speichert die Geometrie ohnehin automatisch).
- **`66a0fb5`**: Settings-Dialog bekam ein sauberes Grid-Layout, ein neues Advanced-Fenster (Feed-Timeout wanderte dorthin), Nur-Lese-Font-Feld mit „Change…"-Button.
- **`a767ead`**/**`1f406b6`**: Die zwei Timestamp-Checkboxen wichen einem `TimestampMode`-Enum-Dropdown (none/added/publish), alte Configs migrieren automatisch.

## Phase 6 — Der große Renderer-Sprung: Direct2D/DirectComposition (21. September)

Das ist der architektonisch bedeutendste Einzel-Commit der ganzen Historie:

**`2195cfd` — Render the ticker with Direct2D/DirectComposition instead of GDI+**: Text wird jetzt *jeden Frame* via DirectWrite/Direct2D auf eine Flip-Model-Swapchain gezeichnet, komponiert von DirectComposition (`WS_EX_NOREDIRECTIONBITMAP`). `Present(1,0)` ersetzt `DwmFlush` + `UpdateLayeredWindow`. Dafür wurden handgeschriebene COM-Bindings (`tickerwindow/gpu.nim`) hinzugefügt, der Pixel-Streifen-Cache aus Phase 3 entfernt, Device-Loss-Handling (Rebuild bei GPU-Reset) ergänzt und der Trenn-Punkt auf die x-Höhe zentriert.

Direkt danach folgte eine Serie von Performance- und Korrektheits-Nacharbeiten, die zeigt, dass ein GPU-Renderer-Wechsel selten in einem Commit fertig ist:

- **`155195d`**: `Present` (vsync-blockierend) läuft nicht mehr unter dem Segment-Lock. DirectWrite-Layouts werden pro Segment-Index gecacht statt nach Text.
- **`7c0ff88`**: Frame-Pacing über das Waitable-Object der Swapchain (max. 1 gequeuter Frame), gemessene Textbreiten werden über Rebuilds hinweg gecacht, Rendering pausiert bei gesperrter Session (WTS-Session-Benachrichtigungen).
- **`4889704`**: Working Set nach jedem Headline-Update trimmen.
- **`f6b382d`**: uxtheme cacht Dark/Light-Mode pro Prozess — das Hamburger-Menü behielt sein erstes Theme nach einem Windows-Theme-Wechsel. Fix: Immersive-Color-Policy vor jedem Öffnen neu einlesen.
- **`3deb5c6`**: Vertikale Textzentrierung war falsch (Paragraph-Alignment 1 = FAR/unten, nicht Mitte — korrekt ist 2).
- **`1102189`**: Trenn-Punkt auf Großbuchstaben zentriert.

**Für Wayland relevant**: Falls dort ebenfalls GDI+/Cairo-artiges Zeichnen-pro-Frame durch etwas GPU-Beschleunigtes ersetzt werden soll (z.B. Qt Quick/QML mit RHI, oder direktes Vulkan/EGL), lohnt sich ein Blick auf `tickerwindow/gpu.nim` als Referenz für die Grundstruktur (Device-Loss-Handling, Frame-Pacing, Präsentation außerhalb von Locks) — die Konzepte übertragen sich, auch wenn die APIs komplett andere sind.

## Phase 7 — Feature-Ausbau: Themes, Netzwerk, Feed-Verwaltung, Tests (21. September, weiter)

Nach dem Renderer-Wechsel kam die bis dahin größte Feature-Welle:

**Theming (`c408836`, `954cd79`, `794ef6b`, `190b0c9`)**: Neue Config-Felder für `themeMode` + eigene Farben, ein reines `theme.nim` mit Light/Dark/Custom-Paletten. Der Ticker zeichnet mit diesen Paletten (Brushes werden bei Änderung neu erzeugt), Dialoge und Popup-Menü folgen dem Preset. Drei feste Presets ersetzten Light/Dark: **Dark Minimal**, **Paper & Ink**, **Cyberpunk** — das Editieren einer Farbe in Advanced schaltet automatisch auf „Custom".

**Netzwerk-Optionen (`44460e6`)**: konfigurierbarer User-Agent, Proxy, Worker-Anzahl.

**Performance-/Systemoptionen (`752811a`, `44460e6`)**: modales Advanced-Fenster mit vier Gruppen (Farben, Netzwerk, Performance, System) — FPS-Cap, Pause bei Hover/Vollbild, Autostart über den `HKCU`-Run-Key, Config-Export/Import.

**Settings-UI-Überarbeitung (`f3c002c`, `0bea1fd`, `256c2c6`, `b346634`, `ccdf568`, `b022027`)**: „Dim after"-Tage/Stunden auf eine Zeile, Checkboxen wurden durch Owner-Draw-Switches ersetzt (rot=aus, grün=an), auf der Feld-Achse ausgerichtet.

**Feed-Verwaltung — der größte Einzelblock (`4111366`, `c2b4017`, `e50114f`, `61c5a50`)**: Feeds sind jetzt Objekte (URL, eigener Name, enabled, Last-Status) statt einer reinen URL-Liste — mit Migration alter Configs. Das Settings-Fenster zeigt eine Zusammenfassung plus „Manage Feeds…", das einen modalen ListView-Dialog mit Hinzufügen/Bearbeiten/Löschen, Hintergrund-Tests (aktualisieren die Status-Spalte) und Umsortieren öffnet. Deaktivierte Feeds werden nicht gefetcht, eigene Namen ersetzen das Headline-Präfix. Der Anzeigename fällt zurück auf den vom Feed gelernten Channel-Titel, dann auf die URL.

**Code-Hygiene erneut (`0f7a828`, `97aab8a`, `d3d3817`)**: totes Rendering-Code aus der GDI+-Streifen-Ära entfernt, Dialog-Klassenregistrierung/Modal-Loop/Tab-Stops in `wincontrols.nim` zentralisiert, geladene Configs werden sanitisiert (Clamping ungültiger Werte aus handeditierten Dateien) und State-Dateien atomar geschrieben (Temp-Datei + Rename).

**Test-Ausbau, der zweite große Schub (`cf68c0d`, `74c9b75`, `78404bc`)**: Headless-Tests, die die echte DirectWrite/D3D11/D2D/DirectComposition-Pipeline und das live laufende Ticker-Fenster ansteuern (Render-Thread, Maus, Drag, Tooltip, Menübefehle, Session-Lock). Ein lokaler HTTP-Testserver für Ende-zu-Ende-Fetch-Tests (Redirects, gzip, Zeichensätze, ETag/304, Fehlerstatus, Proxy, User-Agent, Worker-Threads). Ein „Robot"-Thread, der modale Dialoge über Fenster-Messages durchskriptet (Settings, Advanced, Feed Manager inkl. Live-Tests, Debug). `tools/coverage.py` zur Dokumentation der Test-Suites.

## Phase 8 — Politur und letzte Features (22. September)

**`91a68ad` — der umfangreichste Tages-Commit**:
- Globale und Feed-spezifische Ausschluss-Filter für Titel („Global Filters…", per-Feed „Exclude keywords")
- Globale und Feed-spezifische Highlight-Keywords (spiegelt die Exclude-Filter) mit eigenem Farbwähler in Advanced Settings, unabhängig vom Theme
- Scroll-Sprung bei jedem Feed-Refresh behoben: `sameLayout()` behandelte ein rein kosmetisches Umschalten von `isNew` fälschlich als Layout-Änderung (erzwang kompletten DirectWrite-Layout-Cache-Rebuild); zusätzlich clamped die Render-Loop die verstrichene Zeit eines gestockten Frames, damit ein zukünftiger Stall die Scroll-Position nicht „teleportieren" kann
- kleinere UX-Fixes aus einem Guideline-Audit: Löschbestätigung für Feeds, fehlende Tab-Navigation im Settings-Dialog behoben, „lädt" vs. „keine Feeds"/„keine Schlagzeilen" im leeren Ticker unterschieden, automatisches `https://`-Präfix für eingefügte nackte Domains
- Umbenennung kurzer/unklarer lokaler Variablen für Lesbarkeit im ganzen Code
- `build-release.bat` erweitert um `-d:danger`/`--panics:on`/`--stacktrace:off`/`--passL:-s` für eine kleinere, größenoptimierte Exe

**`273f0e1`**: Ganzwort-Option für Exclude/Highlight-Keywords — ein reiner Substring-Match ließ z.B. „art" auch „cartoon" treffen. Neuer globaler Switch „Match whole words only", wirkt auf Exclude und Highlight, global und pro Feed.

**`6258f5f`**: Rechtsklick öffnet jetzt ebenfalls das Popup-Menü (`WM_CONTEXTMENU`, deckt sowohl echten Rechtsklick als auch die Kontextmenütaste/Shift+F10 ab) — Windows-Konvention, die vorher fehlte.

**`bc9dfae`**: Resize-Handle-Breite von 6px auf 12px verdoppelt und beim Hovern optisch sichtbar gemacht (Tönung wie der Hamburger-Hintergrund) — vorher musste man die exakte Pixelzeile per Gefühl finden.

**`327dd29`**: Pro-Feed-Override für das Refresh-Intervall (Feed-Edit-Dialog, leer = globaler Default). Wichtiger technischer Nebeneffekt: der OS-Timer feuerte vorher nur einmal pro globalem Intervall, wodurch ein kürzeres Pro-Feed-Override nie greifen konnte — der Timer selbst war der Flaschenhals. Fix: fester 1-Minuten-Heartbeat-Timer, die vorhandene `FeedState.nextEligibleCheck`/`isDue`-Logik (schon fürs adaptive Backoff da) entscheidet pro Tick, welche Feeds wirklich fällig sind — praktisch kostenlos, ein nicht-fälliger Feed kostet nur einen Zeitstempel-Vergleich.

**`d6b2ba5`**: OPML-2.0-Import/Export (`src/midashigawa/opml.nim`) im Manage-Feeds-Dialog, damit Feedlisten zu/von anderen RSS-Readern wandern können. Export schreibt ein `<outline>` pro Feed; Import merged in die aktuelle Liste (überspringt bereits vorhandene URLs) und flacht Ordnerverschachtelung anderer Reader ab, da es hier kein Ordnerkonzept gibt. Die `OPENFILENAMEW`-Datei-Picker-Boilerplate wurde in einen gemeinsamen `wincontrols.pickFileDialog`-Helfer extrahiert, den beide Dialoge nutzen. Nebenbei wurden zwei kaputte Tests in `test_dialogs.nim` repariert, die seit `91a68ad` nie erfolgreich liefen (falsche Aufruf-Arität).

## Zusammenfassung: Was auf Wayland fehlt

Vergleicht man den aktuellen Wayland-Stand (`src/desktopticker/*`, Paketname `desktopticker`, mit `tray.nim`, monolithischem `tickerwindow.nim`, `settingsdialog.nim`, `kwinbridge.nim`) mit der obigen Reise, fehlt praktisch alles ab Phase 2:

- **Stabilität/Robustheit**: Fetcher-Härtung (ETag/304, Backoff, Retry-After, Kompression, Charset-Erkennung, Dedup), Crash-Schutz bei kaputten Feed-Entities, atomare State-Writes, sanitisierte Config-Loads.
- **Performance**: Nur bei Bedarf rendern/scrollen, Layout-Caching, Lock-Disziplin (schwere Arbeit außerhalb von Locks), Frame-Pacing.
- **Rename**: `desktopticker` → `midashigawa` (Paket, Modul, Verzeichnisse, sichtbare Strings, Config-Migration).
- **Code-Struktur**: Aufteilung in `fetcher/`, `config/`, `dialogs/` (bzw. Wayland-Äquivalente), `tickerwindow/`-Modulordner statt einer Monolith-Datei.
- **Features**: Feed-Verwaltungsdialog mit Enable/Disable/Rename/Reorder/Tests, globale und pro-Feed Exclude-/Highlight-Keywords (mit Ganzwort-Option), Themes/Presets, Netzwerk-/Performance-/System-Optionen, Timestamp-Modi, Debug-Fenster (statt/zusätzlich zu Tray), Pro-Feed-Refresh-Intervall, OPML-Import/Export.
- **Renderer-Frage**: ob ein GPU-beschleunigter Renderer (Analogon zu Direct2D/DirectComposition, z.B. über Qt Quick/RHI oder EGL/Vulkan) für Wayland sinnvoll ist, wäre eine eigene Entscheidung — die Windows-Erfahrung zeigt aber, dass sich das lohnt, sofern das gewählte Grafik-Backend sauberes Frame-Pacing und Device-Loss-Handling erlaubt.
- **Tests**: Unit-Tests für die reine Logik, Ende-zu-Ende-Fetch-Tests mit lokalem Testserver, ein „Robot", der Dialoge automatisiert durchklickt/durchskriptet.
- **Dokumentation**: README + Benutzerhandbuch, laufend aktualisierte SESSION-NOTES.

Die Windows-Historie legt auch eine sinnvolle Reihenfolge nahe: zuerst Stabilität (Fetcher-Härtung, Crash-Fixes, Umbenennung), dann Struktur (Modul-Split), dann erst der große Feature-/Renderer-Ausbau — Tests am besten parallel zur Stabilisierung, nicht erst ganz am Ende.
