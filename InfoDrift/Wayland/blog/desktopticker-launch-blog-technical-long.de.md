# DesktopTicker: ein Wayland-nativer Newsticker – und was dafür nötig war

Ich habe **DesktopTicker** gebaut, eine kleine eigenständige Desktop-App,
die einen dünnen, rahmenlosen, durchscheinenden Balken zeichnet, der
fortlaufend Schlagzeilen aus RSS/Atom-Feeds über den Bildschirm scrollen
lässt – ein klassischer TV-Newsticker, aber für den Desktop. Geschrieben
in Nim, auf Qt6, gebaut und getestet gegen KDE Plasma 6 unter nativer
Wayland-Sitzung.

## Was er kann

- Scrollt Schlagzeilen aus beliebig vielen RSS- oder Atom-Feeds,
  fortlaufend, mit einstellbarer Geschwindigkeit.
- Rahmenloser, durchscheinender, immer sichtbarer Balken – per Drag
  verschieben, an einer Kante ziehen zum Größenändern.
- Hover über eine Schlagzeile pausiert das Scrollen und zeigt die volle
  Zusammenfassung als Tooltip; Klick öffnet den Link im Browser.
- Neue Schlagzeilen (seit der letzten Aktualisierung) werden
  hervorgehoben; optional können ältere ab einem einstellbaren Alter
  abgedunkelt oder entfernt werden.
- Hover zeigt ein Hamburger-Menü (auch über das Tray-Icon): Jetzt
  aktualisieren, Immer im Vordergrund, Position speichern, Einstellungen
  (Feeds, Aktualisierungsintervall, Scroll-Geschwindigkeit, Schriftarten,
  Deckkraft – alles live anwendbar) und Beenden.
- Kein Taskleisten-Icon – nur Tray. Einstellungen und Fensterposition
  werden in `~/.config/desktopticker/config.json` gespeichert.

Veröffentlicht als fertig lauffähige kompilierte Binary (MIT-lizenziert) –
kein Nim-Toolchain oder Build-Schritt zur Nutzung nötig.

## Der interessante Teil: Wayland lässt dich dein eigenes Fenster nicht positionieren

Diese App ersetzt ein altes KDE-Plasma-Plasmoid gleichen Namens – ein
Widget, das innerhalb von Plasmas Panel-/Widget-System lebte. Ich habe sie
komplett als eigenständige App neu geschrieben, was bedeutete, ein
Problem selbst zu lösen, das Plasmoide gratis bekommen: Fensterposition,
„immer im Vordergrund" und Verstecken aus der Taskleiste, als normales
Top-Level-App-Fenster.

Unter X11 ist das langweilig – normale Qt-Fenster-Flags und `move()`-Aufrufe
erledigen alles. Unter einer nativen Wayland-Sitzung funktioniert davon
nichts, und zwar nicht wegen eines fehlenden Features: Es ist eine
bewusste Protokoll-Einschränkung. Wayland-Compositors teilen
Client-Anwendungen ihre eigene Fensterposition absichtlich nicht mit und
lassen Clients sie auch nicht setzen – eine
Sicherheits-/Isolationseigenschaft des Protokolls, kein Versehen. Als
direkte Folge tun mehrere Qt-Fenster-Hints, die darauf aufbauen – „stays
on top", „skip taskbar" – unter Wayland einfach nichts. Kein Fehler,
keine Exception, sie greifen einfach nicht.

Eine portable Standardlösung dafür gibt es nicht. Was es speziell unter
KDE *gibt*, ist KWins eigene Scripting-Engine über D-Bus, mit
privilegiertem `workspace`-Zugriff auf genau diesen Fenster-/Compositor-
Zustand, den gewöhnliche Client-Apps nicht anfassen können. DesktopTicker
stützt sich direkt darauf: Zur Laufzeit erzeugt es ein kleines
KWin-Skript, injiziert es über `qdbus`
(`org.kde.kwin.Scripting.loadScript`, `.start`, dann `.unloadScript` zum
Aufräumen – jedes Mal mit einem frischen zufälligen Plugin-Namen, damit
nie ein veraltetes Skript wiederverwendet wird) und bittet KWin – das,
anders als die App selbst, diesen Zustand kennen und setzen darf – das
Fenster beim Start und nach einem Drag zu positionieren, es immer im
Vordergrund zu halten und seinen Taskleisten-Eintrag zu verbergen, alles
im Auftrag der App.

Einige Details erwiesen sich als wichtig, alle empirisch gefunden statt
irgendwo dokumentiert:

- Plasma 6s Scripting-API hat Dinge gegenüber Plasma 5 umbenannt – es
  heißt `workspace.windowList()` und `window`, nicht die
  `clientList()`/`client`-Snippets, die in älteren Suchergebnissen noch
  auftauchen. Das Fenster wird über `w.resourceClass == "desktopticker"`
  gematcht.
- Eine neue Position zu schreiben muss das gesamte
  `frameGeometry`-Objekt auf einmal zuweisen
  (`w.frameGeometry = {x, y, width, height}`); die Zuweisung einzelner
  Felder wie `w.frameGeometry.x` bleibt stillschweigend ohne Wirkung.
  Zurückgelesene Werte sind Floats und müssen gerundet werden.
- **Zustand zurückzulesen ist die unangenehmere Richtung.** Ein
  injiziertes Skript hat keine Datei-I/O, und einen fertigen
  D-Bus-Callback-Weg gibt es auch nicht, also `print()`t das Skript eine
  mit einer Nonce versehene Zeile, die im systemd-Journal landet – unter
  der Unit `kwin_wayland_wrapper`, ausdrücklich *nicht* `kwin_wayland`,
  was wie der naheliegende Name aussieht und ebenso plausibel wirkt, als
  wäre `print()` einfach deaktiviert, wenn man den falschen Namen sucht.
  Die App grept das Journal nach ihrer Nonce; der komplette Roundtrip
  dauert rund 155ms, problemlos synchron aus einem Menüklick heraus
  ausführbar.
- „Immer im Vordergrund" brauchte eine eigene, separate Lösung jenseits
  der Positionierung: `WindowStaysOnTopHint` erwies sich auf diesem
  Wayland/KWin-Setup als völlig wirkungslos, bestätigt durch die Abfrage
  der echten `keepAbove`-Eigenschaft eines laufenden Fensters über
  KWin-Scripting, die `false` ergab, obwohl das Qt-Flag gesetzt war und
  die UI-Checkbox als angehakt angezeigt wurde – dieselbe Kategorie
  Problem wie bei der Position, eine Compositor-seitige Entscheidung, die
  der Client nicht über Qt treffen kann. Gelöst durch direktes Setzen von
  `w.keepAbove` über dieselbe Scripting-Brücke, was – anders als die
  Position – überhaupt kein Fenster-Remapping braucht, da es sich um eine
  live setzbare Eigenschaft eines bereits gemappten Fensters handelt.

Nichts wird außerhalb von `~/.config/desktopticker/` installiert, und
alles fällt sanft auf normales Qt-Verhalten zurück – oder wird einfach
nicht angewendet –, wenn `qdbus`, KWin oder `journalctl` nicht verfügbar
sind, z. B. unter X11 oder einem Nicht-KDE-Compositor. Es ist ein
KDE-spezifischer Workaround für eine KDE-spezifische Lücke, keine
allgemeine Wayland-Lösung, aber er bedeutet, dass die App auf dem
Compositor, für den sie gebaut ist, volle
Desktop-Integrationsfunktionen bekommt, statt still zu degradieren.

Das Ziehen selbst nutzt `QWindow::startSystemMove()` – Waylands nativen,
Compositor-unterstützten interaktiven Move – statt jeglicher
Client-seitiger Repositionierung während des Drags. Dieser Aufruf
funktioniert identisch unter X11 und Wayland, sodass es im Drag-Code
selbst keine Plattform-Verzweigung gibt; die KWin-Scripting-Brücke wird
nur für die Teile gebraucht, für die Wayland überhaupt keine API
bereitstellt. Dahin kam es erst nach dem Verwerfen ein paar anderer
Ansätze: Unter XWayland (`QT_QPA_PLATFORM=xcb`) funktioniert schlichtes
`move()` zwar, aber XWayland-Clients bekommen nicht das native
Per-Frame-Throttling des Compositors, was sich als sichtbares Ruckeln der
Scroll-Animation zeigte. Ein handgeschriebenes `LayerShellQt`-Binding
(`nimqt` hat keins) brachte statische verankerte Positionierung zum
Laufen, aber Ziehen über wiederholte `setMargins()`-Aufrufe blieb
ruckelig, selbst gedrosselt auf ~60Hz – einzelne Aufrufe maßen rund
0,007ms, war also kein Aufrufkosten-Problem, sondern etwas
Compositor-seitiges und vom Client aus schlicht nicht messbares –, und
eine Variante, die eine Layer-Shell-Oberfläche an allen vier
Bildschirmkanten verankerte (um die Oberfläche gar nicht zu verschieben,
sondern Ticker-Inhalt stattdessen an einem internen Offset zu zeichnen),
rendert auf diesem Setup absolut nichts auf dem Bildschirm, bestätigt mit
einem isolierten Minimal-Testprogramm außerhalb der App, nicht der
App-Komplexität zugeschrieben. Separat wurde `QOpenGLWidget` versucht, in
der Hoffnung, GPU-Rendering würde die Flüssigkeit verbessern – ein echter
Hardware-GL-Kontext kam problemlos zustande, aber
`WA_TranslucentBackground` funktionierte damit unter keinem der drei
üblichen Fixes (Alpha-Puffergröße pro Widget, ein globales
Standard-Surface-Format vor der `QApplication`-Konstruktion, oder das
Verschachteln des GL-Widgets in einem durchscheinenden Top-Level-Widget
statt es selbst zum Top-Level zu machen) – aufgegeben, und kein Verlust,
da ein paar Zeilen scrollenden Texts bei 60fps das CPU-Raster-Backend
ohnehin nie belastet hätten.

Ich habe außerdem, später, eine Session mit visuellem Feedback während
des Drags verbracht – ein akzentfarbener Rahmen, der beim Ziehen oder
Größenändern erscheinen sollte – und das Feature am Ende komplett fallen
gelassen, statt es auszuliefern. Erwähnenswert, weil die Sackgasse
interessanter ist als das Feature gewesen wäre: Client-seitige
Repaint-Versuche brachten den Rahmen nie dazu, während des Drags zu
rendern, obwohl bestätigt war, dass der Paint-Aufruf selbst korrekt
ausgeführt wurde, bevor der Compositor übernahm – KWins natives
interaktives Move/Resize komponiert die gezogene Oberfläche schlicht
nicht aus neuen Client-Commits neu, während der Grab aktiv ist. Der
Wechsel zu Compositor-seitigem Rendering über denselben
KWin-Scripting-Kanal funktionierte zunächst besser –
`workspace.showOutline()`, die Primitive, die KWin selbst für
Snap-Preview-Umrisse nutzt, verfolgt tatsächlich einen live vom Client
ausgelösten Drag –, aber ihre eingebaute Positions-Übergangsanimation ist
für diskrete Snap-Preview-Sprünge gedacht, nicht für ein sich
kontinuierlich bewegendes Ziel, und hinkte bei einem schnellen echten
Drag sichtbar hinterher, mit einem nachziehenden Geister-Artefakt. Die
nächste Idee, ein eigenes Overlay-Fenster aus dem Skript heraus zu
erzeugen, um diese Animation zu umgehen, stieß ebenfalls an eine Wand:
Reine `.js`-KWin-Skripte haben überhaupt keinen `Qt`/QML-Kontext, und
selbst ein `.qml`-deklaratives Skript (geladen über die separate
`loadDeclarativeScript`-D-Bus-Methode) konnte zwar eine
`Window`-Komponente konstruieren, die lief, aber nie tatsächlich auf dem
Bildschirm erschien. Die eine verbleibende Option – KDEs globale
Animationsgeschwindigkeit für die Dauer jedes Drags kurz auf null zu
setzen – greift in gemeinsam genutzten Desktop-Zustand ein, und genau da
wurde das Feature fallen gelassen statt weiterverfolgt.

Damit sich die Scroll-Animation selbst flüssig anfühlt, war ebenfalls
Feintuning nötig: zeitdelta-basierte Bewegung (nicht feste Pixel-Schritte
pro Tick) mit `Qt::PreciseTimer`, ein Intervall, das aus der
tatsächlichen `QScreen::refreshRate()` abgeleitet wird statt fest auf
16 ms gesetzt zu sein, sowie Subpixel-Float-Positionierung des
gescrollten Texts statt Abrunden auf ganze Pixel. All das musste
zusammenwirken – ein fester 16-ms-Tick (~62,5 Hz) sah auf einem echten
60-Hz-Display fast richtig aus, erzeugte aber ein feines
Schwebungs-Jittern im Repaint-Timing, obwohl die berechnete
Scroll-*Position* bei jedem Tick numerisch korrekt war. Ein
Folgeversuch, Repaints stattdessen über `QWindow::requestUpdate()` zu
steuern, auf der Jagd nach echter Vsync-Synchronisierung, war schlechter
statt besser: Auf diesem Setup wartet `requestUpdate()` bei einem
einfachen Raster-Widget gar nicht auf einen echten
Compositor-Frame-Callback – es feuerte etwa 184.000 Mal pro Sekunde und
trieb die CPU-Auslastung von einer Baseline von ~9% auf ~98%.
Zurückgenommen zugunsten des Timer-basierten Ansatzes.

## Der Build selbst

DesktopTicker ist Nim auf Qt6 über `nimqt` (jerous86/nimqt), das zwei
Patches brauchte, um gegen ein aktuelles Qt (hier 6.10.2) zu bauen, beide
in `scripts/setup-deps.sh` skriptiert, damit eine frische Maschine einfach
funktioniert: `nimqt` bündelt eine veraltete Kopie von Verdigris (dem
Meta-Object-System-Shim, der Qts Signal/Slot-Mechanik aus Nicht-MOC-Sprachen
nutzbar macht), die eine 2-Parameter-Template-Form aufruft, die Qt 6.9+
entfernt hat – behoben, indem aktuelle Verdigris-Header von Upstream
eingespielt wurden; und ein `let` auf Top-Level in `nimqt_paths.nim`
führte bei *jedem* Programmstart bedingungslos `qmake` aus, obwohl nur
Compile-Zeit-Pfadauflösung je genutzt wurde – behoben, indem daraus eine
lazy ausgewertete Prozedur wurde, sodass sie zur Laufzeit einfach nie
aufgerufen wird.

## Ausprobieren

```sh
chmod +x desktopticker
./desktopticker
```

Beginnt sofort mit dem Scrollen eines Standard-Feeds; eigene über
**Einstellungen...** im Tray-Icon hinzufügen. Beste Erfahrung auf KDE
Plasma 6 mit nativem Wayland – läuft auch anderswo, aber
Positions-Persistenz, Immer im Vordergrund und Taskleisten-Ausblenden
werden außerhalb dieses Setups je nach Fenstermanager/Compositor
eventuell nicht respektiert. MIT-lizenziert.
