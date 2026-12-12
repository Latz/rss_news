# GlanceNews for Wayland

The Linux version of the ambient one-headline widget for a Wayland desktop (built and tested on KDE Plasma 6): a
frameless, translucent Qt 6 window (via [nimqt](https://github.com/jerous86/nimqt), like FeedMatrix and newsboard) with
KWin's blur behind it. Headlines, rotation, clusters, feeds and the daemon link are the shared code in `../common`;
what it shows and does is described in `../Linux/README.md`. Data: `~/.config/glancenews` (`feeds.txt`,
`glancenews.conf`, `glancenews.state`, `glancenews.seen`), the same as the GTK version – use one of them at a time.

```
./scripts/build.sh                  # development build -> ./glancenews
nimble release                      # -> ./glancenews-release (optimised, stripped)
nimble test                         # the shared tests and the Wayland parts
./scripts/e2e-test.sh               # on a running Plasma Wayland session: place, tool window, D-Bus, flip
nimble install_user                 # ~/.local/bin/glancenews, de.latz.glancenews.desktop, icon
```

Needs Qt 6 development files (`qmake6`), KDE Frameworks 6 KWindowSystem (the blur; `-d:QK_NO_KF6` builds without it),
a C++ compiler and nimqt with the Verdigris patch for Qt ≥ 6.9 (`../../InfoDrift/Wayland/scripts/setup-deps.sh`),
plus `regex`, `zippy`, `brotli`, `unittest2` from nimble. At run time: Qt 6, KF6WindowSystem, `libsystemd.so.0`
(sd-bus, loaded on demand); KWin and xdg-desktop-portal for the extras below – without them it runs as a plain
Qt window that the compositor places.

## What Wayland gets that the GTK version could not do there

| | |
|---|---|
| **Glass** | KWin blurs the desktop behind the widget's rounded shape (`KWindowEffects`), the Windows version's acrylic. |
| **Place** | KWin puts the widget where it was before it maps (placement script), and reports the place after every drag together with the work area (screen minus panels); kept in `glancenews.state`. First start: the top-right corner of the work area; a saved place outside the work area (another screen setup) goes there too. |
| **Pin on top** | Works again: KWin's `keepAbove` (default on). |
| **Tool window** | Like `WS_EX_TOOLWINDOW` on Windows: no entry in the task manager, the window switcher (Alt+Tab) or the pager. |
| **Expands upwards near the bottom** | The window keeps one tall geometry with the header slot in the middle; the content grows down from it, or up when KWin's work area says there is no room below. Input and blur follow the content's shape (the rest lets the pointer through). |
| **Theme** | "System" follows the desktop's light / dark choice live through xdg-desktop-portal (the GTK version polls every 2 s). |
| **One instance** | GlanceNews owns `de.latz.glancenews` on the session bus; a second start brings the widget forward and exits. |

## Layout of the sources

| Path | Contents |
|---|---|
| `src/glancenews.nim` | the widget (nimqt): drawing, hover / expand, drag (`startSystemMove`), menu, timers, KWin and portal; the headline flow as in the GTK version |
| `src/ambglue.h` | QPainter drawing: rounded tint and cards, text with a line limit and "…", the widget's shape (input + blur) |
| `src/settingsdlg.nim` | the settings window (Qt twin of `../Linux/src/settingsdlg.nim`) |
| `src/appdir.nim` | `$XDG_CONFIG_HOME/glancenews` |
| `../../common/Linux/qtwayland/src` | shared with FeedMatrix and newsboard: `dbus.nim`, `kwinbridge.nim` (place, work area, keepAbove, tool window), `desktop.nim` (portal, one instance), `qtwidgets.nim` + `qtkit.h` (widget kit, events, menu, blur) |
