# DesktopTicker: a Wayland-native news ticker

I built **DesktopTicker**, a standalone desktop app rendering a thin,
frameless, translucent bar that continuously scrolls RSS/Atom headlines
across your screen — a classic TV-news-ticker, for the desktop. Written in
Nim on Qt6, built and tested against KDE Plasma 6 on native Wayland.

- Scrolls any number of RSS/Atom feeds at a configurable speed.
- Drag to move, grab an edge to resize; hover to pause and see the full
  summary, click to open.
- New headlines highlighted; older ones can auto-dim or hide.
- Tray-only, no taskbar icon; settings/position persist to
  `~/.config/desktopticker/config.json`.
- Ready-to-run compiled binary, MIT licensed.

**The interesting part:** on native Wayland, apps aren't told their own
window position and can't reposition themselves — a deliberate protocol
restriction, not a bug. Because of that, Qt's "always on top" and "skip
taskbar" flags, and even `pos()`/`move()`/`saveGeometry()`, silently do
nothing or return stale data there. DesktopTicker works around this by
generating small KWin scripts at runtime and injecting them via `qdbus`,
using KWin's privileged D-Bus scripting engine — which *can* see and set
this state — to position the window, keep it on top, and hide its taskbar
entry on the app's behalf. Reading state back out is the awkward
direction, since an injected script has no file I/O: it `print()`s a
nonce-tagged line that lands in the systemd journal
(`kwin_wayland_wrapper`), which the app then greps for — a round trip that
measures ~155ms end to end. Everything degrades gracefully to plain Qt
behavior if `qdbus`/KWin aren't available, e.g. on X11 or non-KDE
compositors.

Dragging itself uses `QWindow::startSystemMove()`, Wayland's native
compositor-assisted move, which needs no such workaround and works
identically on X11. Getting there ruled out a few other approaches first:
XWayland positioning worked but lost the native compositor's frame
throttling, and `LayerShellQt`-based anchoring hit both drag jank and a
surface that silently failed to render at all in one configuration —
Wayland compositors are opinionated about what a client is and isn't
allowed to do to its own window, and the answer changes by API.

```sh
chmod +x desktopticker
./desktopticker
```

Best experience on KDE Plasma 6 / native Wayland; runs elsewhere with
reduced window-integration behavior. MIT licensed.
