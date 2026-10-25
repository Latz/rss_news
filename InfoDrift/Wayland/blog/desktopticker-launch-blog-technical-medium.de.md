# DesktopTicker: ein Wayland-nativer Newsticker – und was dafür nötig war

Ich habe **DesktopTicker** gebaut, eine kleine eigenständige Desktop-App,
die einen dünnen, rahmenlosen, durchscheinenden Balken zeichnet, der
fortlaufend Schlagzeilen aus RSS/Atom-Feeds über den Bildschirm scrollen
lässt – ein klassischer TV-Newsticker, aber für den Desktop. Geschrieben
in Nim, auf Qt6 über die `nimqt`-Bindings, gebaut und getestet gegen KDE
Plasma 6 unter nativer Wayland-Sitzung.

## Was er kann

- Scrollt Schlagzeilen aus beliebig vielen RSS- oder Atom-Feeds,
  fortlaufend, mit einstellbarer Geschwindigkeit.
- Rahmenloser, durchscheinender, immer sichtbarer Balken – per Drag
  verschieben, an einer Kante ziehen zum Größenändern.
- Hover über eine Schlagzeile pausiert das Scrollen und zeigt die volle
  Zusammenfassung als Tooltip; Klick öffnet den Link im Browser.
- Neue Schlagzeilen werden seit der letzten Aktualisierung hervorgehoben;
  optional können ältere ab einem einstellbaren Alter abgedunkelt oder
  entfernt werden.
- Hamburger-Menü / Tray-Icon: Jetzt aktualisieren, Immer im Vordergrund,
  Position speichern, Einstellungen (Feeds, Aktualisierungsintervall,
  Scroll-Geschwindigkeit, Schriftarten, Deckkraft – alles live
  anwendbar), Beenden.
- Kein Taskleisten-Icon – nur Tray. Einstellungen und Fensterposition
  werden in `~/.config/desktopticker/config.json` gespeichert.

Veröffentlicht als fertig lauffähige kompilierte Binary (MIT-lizenziert) –
kein Nim-Toolchain oder Build-Schritt zur Nutzung nötig.

## Der interessante Teil: Wayland lässt dich dein eigenes Fenster nicht positionieren

Diese App ersetzt ein altes KDE-Plasma-Plasmoid gleichen Namens, das
Fensterpositionierung gratis von Plasmas Widget-System bekam. Es als
eigenständige App neu zu schreiben bedeutete, das selbst zu lösen – auf
nativem Wayland erfahren Apps ihre eigene Fensterposition nie und können
sie auch nicht setzen. Das ist eine bewusste Protokoll-Einschränkung,
kein fehlendes Feature, und sie führt dazu, dass mehrere gewöhnliche
Qt-Fenster-Flags („stays on top", „skip taskbar") dort einfach nichts
tun. `WindowStaysOnTopHint` ist ein gutes Beispiel für diesen
Fehlermodus: kein Fehler, keine Exception – die Checkbox in der UI kann
„angehakt" anzeigen, und das Flag kann tatsächlich am `QWidget` gesetzt
sein, während eine Live-Abfrage der echten, Compositor-seitigen
`keepAbove`-Eigenschaft des Fensters trotzdem `false` liefert.

Dafür gibt es keine portable Lösung, aber KDEs KWin-Compositor stellt
seine eigene Scripting-Engine über D-Bus bereit, mit privilegiertem
`workspace`-Zugriff auf genau diesen Fensterzustand. Also erzeugt
DesktopTicker zur Laufzeit kleine KWin-Skripte, injiziert sie über
`qdbus` (`org.kde.kwin.Scripting.loadScript` / `.start` / `.unloadScript`)
und bittet KWin – das diesen Zustand, anders als die App selbst, kennen
und setzen darf – das Fenster beim Start und nach einem Drag zu
positionieren, es über `w.keepAbove` immer im Vordergrund zu halten und
seinen Taskleisten-Eintrag zu verbergen, alles im Auftrag der App.
Fenster werden über `w.resourceClass == "desktopticker"` gematcht, mit
Plasma 6s `workspace.windowList()`-API (Plasma 5s im Netz kursierende
`workspace.clientList()`-Snippets funktionieren hier nicht). Eine neue
Position zu schreiben muss als einzelne Zuweisung des gesamten
`frameGeometry`-Objekts geschehen (`{x, y, width, height}`) – die
Zuweisung einzelner Felder wie `w.frameGeometry.x` bleibt stillschweigend
ohne Wirkung. Zustand zurückzulesen ist die unangenehmere Richtung, da
einem injizierten Skript keine Datei-I/O zur Verfügung steht: Es `print()`t
eine mit einer Nonce versehene Zeile, die im systemd-Journal landet –
unter der Unit `kwin_wayland_wrapper` (nicht dem naheliegenderen
`kwin_wayland`) –, nach der die App dann grept. Der komplette Roundtrip
dauert rund 155ms, problemlos synchron aus einem Menüklick heraus
ausführbar. Nichts wird außerhalb von `~/.config/desktopticker/`
installiert, und alles fällt sanft auf normales Qt-Verhalten zurück, wenn
`qdbus`/KWin/`journalctl` nicht verfügbar sind, z. B. unter X11 oder
einem Nicht-KDE-Compositor.

Das Ziehen nutzt `QWindow::startSystemMove()` – Waylands nativen,
Compositor-unterstützten interaktiven Move –, der identisch unter X11
funktioniert, sodass es im Drag-Code selbst keine Plattform-Verzweigung
gibt; die KWin-Brücke wird nur für die Teile gebraucht, für die Wayland
überhaupt keine Client-API bereitstellt. Dahin kam es erst nach dem
Verwerfen ein paar anderer Ansätze: Unter XWayland
(`QT_QPA_PLATFORM=xcb`) funktioniert schlichtes `move()` zwar, aber
XWayland-Clients bekommen nicht das native Per-Frame-Throttling des
Compositors, was sich als sichtbares Ruckeln der Scroll-Animation zeigte.
Ein handgeschriebenes `LayerShellQt`-Binding (`nimqt` hat keins) brachte
statische verankerte Positionierung zum Laufen, aber Ziehen über
wiederholte `setMargins()`-Aufrufe blieb ruckelig, selbst gedrosselt auf
60Hz – einzelne Aufrufe maßen ~0,007ms, war also kein
Aufrufkosten-Problem, sondern etwas Compositor-seitiges und vom Client
aus nicht messbares –, und eine an allen vier Bildschirmkanten verankerte
Layer-Shell-Oberfläche (als Versuch, die Oberfläche überhaupt nicht zu
verschieben) rendert auf diesem Setup gar nichts, bestätigt mit einem
isolierten Minimal-Testprogramm außerhalb der App.

Damit sich die Scroll-Animation flüssig anfühlt, war zusätzliches Feintuning
nötig: zeitdelta-basierte Bewegung mit `Qt::PreciseTimer`, ein Intervall,
das aus der tatsächlichen `QScreen::refreshRate()` abgeleitet wird statt
fest auf 16 ms gesetzt zu sein, sowie Subpixel-Float-Positionierung des
gescrollten Texts. Ein fester 16-ms-Tick (~62,5 Hz) sah auf einem echten
60-Hz-Display fast richtig aus, erzeugte aber ein feines
Schwebungs-Jittern im Repaint-Timing, obwohl die berechnete Scroll-Position
bei jedem Tick numerisch korrekt war. Ein späterer Versuch, Repaints
stattdessen über `QWindow::requestUpdate()` für echte
Vsync-Synchronisierung zu steuern, war schlechter statt besser: Auf diesem
Setup wartet `requestUpdate()` bei einem einfachen Raster-Widget gar
nicht auf einen echten Compositor-Frame-Callback – es feuerte etwa
184.000 Mal pro Sekunde, was die CPU-Auslastung von ~9% auf ~98% trieb.
Zurückgenommen zugunsten des Timer-basierten Ansatzes.

## Ausprobieren

```sh
chmod +x desktopticker
./desktopticker
```

Beginnt sofort mit dem Scrollen eines Standard-Feeds; eigene über
**Einstellungen...** hinzufügen. Beste Erfahrung auf KDE Plasma 6 mit
nativem Wayland – läuft auch anderswo, aber Positions-Persistenz, Immer
im Vordergrund und Taskleisten-Ausblenden werden außerhalb dieses Setups
eventuell nicht respektiert. MIT-lizenziert.
