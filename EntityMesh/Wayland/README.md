# EntityMesh (Linux / Wayland)

The news as a knowledge graph (see `../Linux/README.md` and `../Windows/README.md`): the same application
(`../common`) in a Qt 6 window through nimqt, for Wayland desktops (KDE Plasma first). Data folder, feeds, the
feeddaemon, the matrix.db of EchoChamber, mouse and keys are exactly as in the GTK version (`../Linux/README.md`);
both versions share `~/.local/share/entitymesh`.

Build: `nimble dev` (→ `./entitymesh`) or `nimble release` (→ `./entitymesh-release`). Tests: `nimble test`.
Install: `nimble install_user` (program, `.desktop` file, icon into `~/.local`).
Build requirements: Qt 6 development files (`qt6-base-dev`, `qmake6`), nimqt (`nimble install nimqt`),
KF6 KWindowSystem (`libkf6windowsystem-dev`, needed by the shared Qt kit; without it build with `-d:QK_NO_KF6`),
`libssl-dev`; at run time also `libsqlite3.so.0`.

Differences to the GTK version:
* Light / dark follows the desktop live through xdg-desktop-portal (Qt's own guess when the portal has no opinion)
  instead of polling every 2 s.
* The window is opaque (no glass), as on GTK.
* `ENTITYMESH_SCREENSHOT=<file.png>` (`ENTITYMESH_SCREENSHOT_MS`, default 5000) saves the window as a picture and quits.

## Layout of the code

    src/entitymesh.nim               the Qt widget (nimqt): paint, keys, mouse, wheel, activation, portal theme
    src/entitymesh/platform.nim      timers on the widget, UI-thread messages (posted QEvent), worker pipe, inotify
    src/entitymesh/gfx.nim           the drawing primitives on QPainter
    src/entitymesh/emglue.h          the C++ half of gfx (text cache: QStaticText / wrapped lines) and small Qt helpers
    src/entitymesh/settingsdlg.nim   the AI settings dialog (shared Qt widget kit, ../../../common/Linux/qtwayland)
    src/entitymesh/secret.nim        API key at rest (plain text, file mode 0600)

A frame that asks for the next one (the layout is still moving) is queued after the current paint (`em::updateSoon`);
the compositor's frame callback paces it to the display. An idle window draws nothing.
