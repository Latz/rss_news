# FeedMatrix for Wayland

The Linux version of FeedMatrix for a Wayland desktop (built and tested on KDE Plasma 6): one Qt 6 window (via
[nimqt](https://github.com/jerous86/nimqt), like InfoDrift) drawn with QPainter on the same monospace cell grid as the
Windows version. Look, keys, commands, `feeds.json` / `settings.json`, full text and pictures are those of
`../Windows/README.md` – the program is the same code (`../common/src/feedmatrix`).

```
./scripts/build.sh                  # development build -> ./feedmatrix
nimble release                      # -> ./feedmatrix-release (optimised, stripped)
nimble test                         # tests without a desktop (Qt parts offscreen)
./scripts/e2e-test.sh               # on a running Plasma Wayland session: window, KWin, D-Bus, taskbar
nimble install_user                 # ~/.local/bin/feedmatrix, de.latz.feedmatrix.desktop, icon
feedmatrix --import-opml feeds.opml
```

Needs Qt 6 development files (`qmake6`), a C++ compiler and nimqt with the Verdigris patch for Qt ≥ 6.9 (InfoDrift's
`../../InfoDrift/Wayland/scripts/setup-deps.sh` installs and patches it), plus `zippy`, `brotli`, `unittest2` from
nimble. At run time: Qt 6, `libsystemd.so.0` (sd-bus, loaded on demand) and for the extras below KWin and
xdg-desktop-portal; without them FeedMatrix runs as a plain Qt window.

## What is Wayland-specific

| | |
|---|---|
| **Window place** | A Wayland client never learns where its window is and cannot move it. As in InfoDrift, FeedMatrix asks KWin through scripts it loads over D-Bus: on start a placement script puts the window where it was before it maps, on quit a script reports the frame's position – here by calling FeedMatrix's own D-Bus object (`callDBus` → `de.latz.feedmatrix.Geometry`) instead of a line in the journal. Kept in `window.txt` (`x:y:width:height`, the size is the client area's). |
| **One instance** | FeedMatrix owns `de.latz.feedmatrix` on the session bus. A second `feedmatrix` (also `feedmatrix file.opml` from the file manager, or `--import-opml`) hands its arguments and its `XDG_ACTIVATION_TOKEN` to the running one (`Activate`) and exits; the running FeedMatrix imports the file and raises its window with the token (xdg-activation, Qt's `requestActivate`), or through KWin without one. |
| **Taskbar** | The progress of the own fetching as a bar on FeedMatrix's taskbar button, no unread badge (`com.canonical.Unity.LauncherEntry`; Plasma finds the button through `de.latz.feedmatrix.desktop`, so install it). Replaces the turning icon colours of Windows. |
| **Colours** | Theme `auto` (the default here, `:theme auto`, settings window) follows the desktop: light / dark (`color-scheme`) and the accent colour (`accent-color`, mapped to the nearest of blue, violet, teal, grass, amber) from xdg-desktop-portal, live when they change (`SettingChanged`). |
| **Autostart** | Settings tab System, "Start with the session": an XDG autostart entry `~/.config/autostart/de.latz.feedmatrix.desktop` pointing at the running program (the file is the truth; Windows: the Run key). |
| **Activating click** | The click that brings the window back only activates it (as `MA_ACTIVATEANDEAT` on Windows); the focus stays in its pane. |
| **App id** | `de.latz.feedmatrix` (desktop file name): taskbar entry, icon, KWin window rules. Native Wayland, HiDPI and fractional scaling by Qt (logical pixels, crisp text). |

Linux instead of Win32 also: inotify watches `settings.json` / `feeds.json`; links open through `QDesktopServices`
(KIO / the portal's OpenURI); the Linux feeddaemon delivers over its socket (the articles come with the event, there is
no `feeds.db`); the daemon token is stored as typed (Windows: DPAPI), the folder is made readable by the user only.

## Layout

| Path | Contents |
|---|---|
| `src/feedmatrix.nim` | the Qt widget (paint, keys, mouse, wheel, timers, wake-ups), start-up, single instance, window place |
| `src/feedmatrix/win.nim` | the platform calls of the neutral code (twin of `../Windows/src/feedmatrix/win.nim`) |
| `src/feedmatrix/gfx.nim` | SignalGrid's drawing API on QPainter; `qtglue.h` caches prepared texts (QStaticText) in C++ |
| `src/feedmatrix/keys.nim` | Qt key events → the key + character pair the neutral input code gets from Windows |
| `src/feedmatrix/autotheme.nim` | theme `auto`: the FeedMatrix palette nearest to the desktop's light / dark and accent colour |
| `../../common/Linux/qtwayland/src` | shared with newsboard: `dbus.nim` (a small sd-bus client, `libsystemd.so.0` loaded at run time), `kwinbridge.nim` (KWin scripts), `desktop.nim` (portal colours, taskbar, single instance) |
| `src/feedmatrix/feedmenu.nim`, `logwin.nim` | feed menu and stats, fetch log (Qt widgets) |
| `src/reader2/` | Linux twins of reader2's `textloader`, `imageloader` (decoding by QImage: `pixels.nim`), `askdlg`, `settingsdlg` |
| `src/winsys.nim` | stand-in for the Windows module that reader2's `settings.nim` and `prefs.nim` import by name |

`src/feedmatrix.nim.cfg` puts these before reader2's Windows folder on the search path, so the neutral modules and
reader2's `settings` / `daemonfeed` (used unchanged) import them by name.

## Linux and Windows in step (dual boot)

At login this happens by itself: the autostart entry (settings, tab System) starts `feedmatrix --autostart`, which first
runs `feedmatrix-sync` (the script below, installed by `nimble install_user`; at most 120 s, output in `sync.log`) and then
opens as usual; a missing or read-only Windows partition only shows in the log.

`../tools/sync_feedmatrix.py` synchronises this FeedMatrix with the Windows one on the mounted Windows partition (found under
`/mnt/*/Users/*/AppData/Roaming/feedmatrix`, or `--windows DIR`); both programs must be closed. Subscriptions (feeds,
folders, titles, pictures switch, READ view) go both ways including removals, each side gets the stories it lacks (with
cached full text), a story read on either side is read on both (read always wins, "unread again" does not travel), and
starred / read later follow the side that changed them since the last sync. The state of the
last sync is kept in `sync-base.db`; the first sync only adds (read or starred on either side counts). `--dry-run`
shows what would change, `--prefer windows` lets Windows win when both changed the same feed. Each run that changes something keeps
one copy of both databases (`feedmatrix.db.bak-sync`) and of both `feeds.json` (`.bak-sync`). Per PC and not synchronised:
`settings.json`, `feedstate.json`, the picture cache.

## Files

`~/.config/feedmatrix/` (`$XDG_CONFIG_HOME/feedmatrix`): `feedmatrix.db`, `feedstate.json`, `settings.json`, `feeds.json`,
`images/` as on Windows, `window.txt`, and from the sync `sync-base.db` and `sync.log`.
