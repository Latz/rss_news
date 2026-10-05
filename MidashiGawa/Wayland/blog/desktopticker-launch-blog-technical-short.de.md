# DesktopTicker: ein Wayland-nativer Newsticker

Ich habe **DesktopTicker** gebaut, eine eigenständige Desktop-App, die
einen dünnen, rahmenlosen, durchscheinenden Balken zeichnet, der
fortlaufend RSS/Atom-Schlagzeilen über den Bildschirm scrollen lässt – ein
klassischer TV-Newsticker, für den Desktop. Geschrieben in Nim auf Qt6,
gebaut und getestet gegen KDE Plasma 6 unter nativem Wayland.

- Scrollt beliebig viele RSS/Atom-Feeds mit einstellbarer Geschwindigkeit.
- Per Drag verschieben, an einer Kante ziehen zum Größenändern; Hover
  pausiert und zeigt die volle Zusammenfassung, Klick öffnet den Link.
- Neue Schlagzeilen hervorgehoben; ältere können automatisch abgedunkelt
  oder ausgeblendet werden.
- Nur im Tray, kein Taskleisten-Icon; Einstellungen/Position werden in
  `~/.config/desktopticker/config.json` gespeichert.
- Fertig lauffähige kompilierte Binary, MIT-lizenziert.

**Der interessante Teil:** Auf nativem Wayland erfahren Apps ihre eigene
Fensterposition nicht und können sich auch nicht selbst repositionieren –
eine bewusste Einschränkung des Protokolls, kein Bug. Deshalb tun Qts
„Immer im Vordergrund"- und „In Taskleiste ausblenden"-Flags, und sogar
`pos()`/`move()`/`saveGeometry()`, dort einfach nichts oder liefern
veraltete Daten. DesktopTicker umgeht das, indem es zur Laufzeit kleine
KWin-Skripte generiert und sie über `qdbus` injiziert – über KWins
privilegierte D-Bus-Scripting-Engine, die diesen Zustand *tatsächlich*
sehen und setzen kann, um das Fenster zu positionieren, es im Vordergrund
zu halten und seinen Taskleisten-Eintrag zu verbergen. Zustand
zurückzulesen ist die unangenehmere Richtung, da ein injiziertes Skript
keine Datei-I/O hat: Es `print()`t eine mit einer Nonce versehene Zeile,
die im systemd-Journal landet (`kwin_wayland_wrapper`), nach der die App
dann grept – ein Roundtrip von insgesamt ~155ms. Alles fällt sanft auf
normales Qt-Verhalten zurück, wenn `qdbus`/KWin nicht verfügbar sind, z. B.
unter X11 oder nicht-KDE-Compositors.

Das Ziehen selbst nutzt `QWindow::startSystemMove()`, Waylands nativen,
compositor-unterstützten Move – dafür braucht es keinen solchen Workaround,
und es funktioniert identisch unter X11. Bis dahin fielen erst ein paar
andere Ansätze durch: Positionierung über XWayland funktionierte, verlor
aber das native Frame-Throttling des Compositors, und eine
`LayerShellQt`-basierte Verankerung hatte sowohl Drag-Ruckler als auch
eine Oberfläche, die in einer Konfiguration schlicht gar nicht rendert –
Wayland-Compositors haben klare Meinungen darüber, was ein Client mit
seinem eigenen Fenster darf und was nicht, und die Antwort ändert sich
von API zu API.

```sh
chmod +x desktopticker
./desktopticker
```

Beste Erfahrung auf KDE Plasma 6 / nativem Wayland; läuft auch anderswo,
mit reduzierter Fenster-Integration. MIT-lizenziert.
