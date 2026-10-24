# GlanceNews (Linux)

Tiny ambient desktop widget that shows one RSS headline at a time (Nim, GTK 4, Cairo/Pango). The headline logic is shared with the Windows version (`../common`).

Build: `nimble build_release` (or `nim c -o:build/glancenews src/glancenews.nim`). Tests: `nimble test`. Install: `nimble install_user`.
Build requirements (pkg-config): `libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev`.

- `~/.config/glancenews/feeds.txt` (`$XDG_CONFIG_HOME`, created on first run): one `Name | URL` per line.
- Right-click > Settings: how often the headline changes and the feeds are fetched, theme (system/dark/light), feeddaemon on/off and the feed list. Saved in `glancenews.conf` (intervals, theme) and `feeds.txt` (feeds, `# feedDaemon=never`) in `~/.config/glancenews/`.
- `~/.config/glancenews/glancenews.seen`: which headlines were shown and how often, so a restart does not begin with the same stories again (entries expire after 3 days).
- Hover: pause + expand (summary, publisher pills, Read More). Leave: collapse, rotation resumes after 2s.
- Drag anywhere to move (compositor-driven); click opens the article; right-click: pin, next, open, refresh, quit.
- Accent bar: grey = standard, blue = multi-source cluster, orange = breaking.
- Fetching goes through the feeddaemon when it runs, otherwise through feedcore (`feedDaemon=never` in feeds.txt keeps it off the daemon).

Window position and "Pin on top": GTK 4 gives a client neither (Wayland by design), so under X11 they are handled through Xlib (`src/x11win.nim`; libX11 and `gdk_x11_*` are loaded at run time, nothing is linked): the position is saved and restored, "Pin on top" sets `_NET_WM_STATE_ABOVE`, and near the bottom of the work area (panels excluded) the widget expands upwards instead of leaving the screen. Under Wayland these three are not available: the compositor places the window, "Pin on top" is only remembered (use a window-manager rule), and the widget cannot flip upwards. The background is a translucent tint (dark or light, following the desktop's colour scheme; polled every 2 s); a real blur is not available portably.
