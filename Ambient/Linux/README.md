# GlanceNews (Linux)

Tiny ambient desktop widget that shows one RSS headline at a time (Nim, GTK 4, Cairo/Pango). The headline logic is shared with the Windows version (`../common`).

Build: `nimble build_release` (or `nim c -o:build/glancenews src/glancenews.nim`). Tests: `nimble test`. Install: `nimble install_user`.
Build requirements (pkg-config): `libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev`.

- `~/.config/glancenews/feeds.txt` (`$XDG_CONFIG_HOME`, created on first run): one `Name | URL` per line.
- Hover: pause + expand (summary, publisher pills, Read More). Leave: collapse, rotation resumes after 2s.
- Drag anywhere to move (compositor-driven); click opens the article; right-click: pin, next, open, refresh, quit.
- Accent bar: grey = standard, blue = multi-source cluster, orange = breaking.
- Fetching goes through the feeddaemon when it runs, otherwise through feedcore (`feedDaemon=never` in feeds.txt keeps it off the daemon).

Limits of GTK 4 on purpose (no X11-specific code): the window position is not saved or restored (Wayland gives clients no position) and "Pin on top" is only remembered, not enforced - use a window-manager rule (always on top) for that. The background is a translucent dark tint; a real blur is not available portably.
