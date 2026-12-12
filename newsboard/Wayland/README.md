# Newsboard for Wayland

The Linux version of the news board for a Wayland desktop (built and tested on KDE Plasma 6): a frameless, translucent
Qt 6 window (via [nimqt](https://github.com/jerous86/nimqt), like InfoDrift and FeedMatrix) with KWin's blur behind it,
drawn with QPainter; settings windows from Qt widgets. Behaviour, ranking, AI and storage are the shared code in
`../common`; see `../common/README.md` for what the program does and `../common/Anleitung.md` / `Manual.md` for the
user guide. Data and translations are where the GTK version (`../Linux`) keeps them (`~/.config/newsboard`), so both
can be used on the same data, one at a time.

```
./scripts/build.sh                  # development build -> ./newsboard
nimble release                      # -> ./newsboard-release (optimised, stripped)
nimble test                         # the shared tests and the Wayland parts (Qt offscreen)
./scripts/e2e-test.sh               # on a running Plasma Wayland session: window, KWin, D-Bus
nimble install_user                 # ~/.local/bin/newsboard, de.latz.newsboard.desktop, icon
```

Needs Qt 6 development files (`qmake6`), KDE Frameworks 6 KWindowSystem (the blur; `-d:QK_NO_KF6` builds without it),
a C++ compiler and nimqt with the Verdigris patch for Qt ≥ 6.9 (`../../InfoDrift/Wayland/scripts/setup-deps.sh`),
plus `zippy`, `brotli`, `unittest2` from nimble. At run time: Qt 6, KF6WindowSystem, `libsystemd.so.0` (sd-bus, loaded
on demand); KWin and xdg-desktop-portal for the extras below – without them the board runs as a plain Qt window.

## What the Wayland version adds over the GTK one

| | |
|---|---|
| **Glass** | KWin blurs the desktop behind the translucent window in its rounded shape (`KWindowEffects::enableBlurBehind`) – the look of the Windows version. Ctrl + mouse wheel changes the opacity, as on Windows. |
| **Window place** | A Wayland client never learns where its window is. A KWin script reports the place after every move or resize (what `WM_EXITSIZEMOVE` is on Windows) by calling newsboard's own D-Bus object, and once more when the board closes; on start a placement script puts the window back where it was before it is shown. Saved in `settings.json` (`windowX/Y/W/H`) like on Windows. |
| **Always on top** | Back in the context menu: KWin's `keepAbove`, set through a script (a GTK or Qt client cannot raise itself on Wayland). |
| **Tray** | The tray button (between settings and close) hides the board into the system tray (StatusNotifierItem, Plasma's notification area); click the icon to bring it back, right click: Open / Quit. Shown only where a tray exists. |
| **Colours** | "Automatic" follows the desktop through xdg-desktop-portal: light / dark and also the accent colour, live when they change. |
| **One instance** | newsboard owns `de.latz.newsboard` on the session bus; a second start raises the running board (xdg-activation token, or KWin without one) and exits. |
| **App id** | `de.latz.newsboard` (desktop file name): taskbar entry, icon, KWin window rules. Native Wayland, HiDPI and fractional scaling by Qt. Moving and resizing are the compositor's (`startSystemMove` / `startSystemResize`). |

## Layout of the sources

| Path | Contents |
|---|---|
| `src/newsboard.nim` | entry point: `AppOps` for the shared controller |
| `src/newsboard/ui/app_qt.nim` | the window (nimqt), pointer handling, timers, context menu, tray, D-Bus / KWin / portal |
| `src/newsboard/ui/canvas_qt.nim` | the drawing primitives of the board view on QPainter, picture decoding with QImage |
| `src/newsboard/ui/dialogs_qt.nim`, `advanceddialog_qt.nim`, `messagedialogs_qt.nim` | settings, advanced settings, debug and message windows (twins of the GTK ones) |
| `src/newsboard/nbglue.h` | the C++ side of the canvas: layers for the tab crossfade, text, pictures |
| `../../common/Linux/qtwayland/src` | shared with FeedMatrix and Ambient: `dbus.nim` (sd-bus), `kwinbridge.nim`, `desktop.nim` (portal, taskbar, one instance), `qtwidgets.nim` + `qtkit.h` (widget kit with the API of the GTK version's `gtkwidgets.nim`, thread-safe events, tray, blur, menu) |

The only change to the shared code is `platform.accentHook` (the desktop's accent colour for the automatic theme; nil
on Windows and in the GTK version).
