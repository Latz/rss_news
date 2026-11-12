# Myzel-Reader (Linux / Wayland)

Der Myzel-Reader aus `../Windows` (siehe `../Windows/README.md`: Konzept, Bedienung, Feeddaemon) unter Wayland.
Programmlogik, Graph, Layout, Aehnlichkeit, Poller und Zeichenmodule (`render/`) sind **dieselben Dateien** wie unter
Windows; nur deren `win32/`-Schicht (Direct2D, DirectWrite, Win32-Fenster, DWM-Glas) ist hier in `src/qt` auf Qt 6
nachgebaut, mit derselben Schnittstelle. `myzel.nim` und `render/*.nim` importieren unter Linux `qt/...` statt
`win32/...` (`when defined(windows)`).

## Bauen, Testen, Installieren

    nimble dev            # -> ./myzel   (scripts/build.sh)
    nimble release        # -> ./myzel-release
    nimble test           # die plattformneutralen Tests aus ../Windows/tests unter Linux (nicht t_daemon, t_switch)
    nimble install_user   # ~/.local/bin/myzel und die .desktop-Datei

Voraussetzungen: Nim >= 2.0, `qt6-base-dev` (`qmake6` liefert die Pfade), `libkf6windowsystem-dev` fuer KWins Blur
(ohne: `QK_NO_KF6=1 scripts/build.sh`), `libssl-dev`; zur Laufzeit `libsqlite3.so.0`.

## Unterschiede zu Windows

* **Daten:** `$XDG_DATA_HOME/myzel` (sonst `~/.local/share/myzel`): `myzel.db`, `config.json`, `myzel.log`.
* **Feeddaemon:** der lokale Linux-Daemon (Socket) oder ein externer per HTTP wie unter Windows; unter Linux kommen die
  Artikel immer mit dem Ereignis (es gibt keine `feeds.db`).
* **Fenster:** rahmenlos mit eigener Titelleiste und runden Ecken wie unter Windows; Ziehen an der Titelleiste und an den
  Raendern uebergibt Verschieben / Groesse an den Compositor, Doppelklick auf die Titelleiste maximiert.
* **Glas:** das Fenster ist durchscheinend, KWin blurt dahinter (`G`, Strg+Rad wie unter Windows).
* **Zeichnen:** QPainter in ein Bild in Fenstergroesse, das `present` aufs Fenster kopiert. Kleine Kreise (die Knoten)
  und die Glows der Fruchtkoerper sind vorgerenderte Sprites, Texte gecacht. Bildtakt: 60 FPS bis 2 s nach jeder
  Eingabe, sonst 30 (das Netz atmet weiter). Im Leerlauf etwa ein Drittel eines CPU-Kerns.
* **Schrift:** Segoe UI, sonst Noto Sans / Cantarell / DejaVu Sans (8 % kleiner, die Layouts sind fuer Segoe UI gemacht).
* `F11` (Geraeteverlust simulieren) baut hier nur den Backbuffer neu auf.

## Tests und Diagnose

* `MYZEL_SCREENSHOT=<datei.png> [MYZEL_SCREENSHOT_MS=8000] ./myzel` speichert ein Bild und beendet sich.
* `scripts/build.sh -d:mqTrace -o:build/myzel-trace`: alle 120 Bilder die Zeichenzeit je Art (Glow, Kreise, Text,
  Layouts, Rechtecke) und `present` auf stderr.

## Struktur

    src/mycel.nim          bindet ../../Windows/myzel.nim ein (das Programm)
    src/qt/mycelqt.h       Qt-Seite: Fenster, Ereignis-Warteschlange, Backbuffer, Zeichenprimitive, Text, Sprites
    src/qt/d2d.nim         Ersatz fuer win32/d2d.nim (Gfx, Farben, Pfade, Glow, Clips, Offscreen-Bilder)
    src/qt/dwrite.nim      Ersatz fuer win32/dwrite.nim (Schriften, Textlayouts)
    src/qt/com.nim         Handles und comRelease
    src/qt/window.nim      Ersatz fuer win32/window.nim (Eingabezustand, Tastencodes wie Windows, Fensterbefehle)
    src/qt/glass.nim       Ersatz fuer glass.nim (KWin-Blur)
