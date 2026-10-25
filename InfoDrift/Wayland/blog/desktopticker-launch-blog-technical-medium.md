# DesktopTicker: a Wayland-native news ticker, and what it took to get there

I built **DesktopTicker**, a small standalone desktop app that renders a
thin, frameless, translucent bar which continuously scrolls headlines from
RSS/Atom feeds across your screen — a classic TV-news-ticker, but for your
desktop. It's written in Nim, on top of Qt6 via the `nimqt` bindings, and
it's built and tested against KDE Plasma 6 running a native Wayland
session.

## What it does

- Scrolls headlines from any number of RSS or Atom feeds, continuously,
  at a configurable speed.
- Frameless, translucent, always-visible bar — drag to move, grab an edge
  to resize.
- Hover a headline to pause scrolling and see its full summary as a
  tooltip; click it to open the link in your browser.
- New headlines are highlighted since the last refresh; optionally dim or
  remove headlines older than a configurable age.
- Hamburger menu / tray icon: Refresh Now, Always on Top, Save Position,
  Settings (feeds, refresh interval, scroll speed, fonts, opacity — all
  applied live), Quit.
- No taskbar icon — tray only. Settings and window position persist to
  `~/.config/desktopticker/config.json`.

Published as a ready-to-run compiled binary (MIT licensed) — no Nim
toolchain or build step required to use it.

## The interesting part: Wayland doesn't let you position your own window

This app replaces an old KDE Plasma plasmoid of the same name, which got
window positioning for free from Plasma's widget system. Rewriting it as
a standalone app meant solving that myself — on native Wayland, apps are
never told their own window position and can't set it either. That's a
deliberate protocol restriction, not a missing feature, and it means
several ordinary Qt window flags ("stays on top", "skip taskbar") just
silently do nothing there. `WindowStaysOnTopHint` in particular is a good
example of the failure mode: no error, no exception, the checkbox in the
UI can show "checked" and the flag can be genuinely set on the `QWidget`,
while a live query of the window's real compositor-side `keepAbove`
property still comes back `false`.

There's no portable fix for this, but KDE's KWin compositor exposes its
own scripting engine over D-Bus with privileged `workspace` access to
exactly this kind of window state. So DesktopTicker generates small KWin
scripts at runtime, injects them via `qdbus` (`org.kde.kwin.Scripting.
loadScript` / `.start` / `.unloadScript`), and asks KWin — which *is*
allowed to touch this state — to position the window on startup and after
a drag, keep it always-on-top via `w.keepAbove`, and hide its taskbar
entry, on the app's behalf. Windows are matched by `w.resourceClass ==
"desktopticker"` using Plasma 6's `workspace.windowList()` API (Plasma 5's
`workspace.clientList()` snippets floating around online don't apply
here). Writing a new position has to be a single assignment of the whole
`frameGeometry` object (`{x, y, width, height}`) — assigning individual
fields like `w.frameGeometry.x` silently doesn't persist. Reading state
back out is the awkward direction, since an injected script has no file
I/O available to it: it `print()`s a nonce-tagged line, which lands in
the systemd journal under the unit `kwin_wayland_wrapper` (not the more
obvious `kwin_wayland`), and the app greps the journal for that nonce — a
full round trip that measures roughly 155ms, comfortably fine to run
synchronously from a menu click. Nothing is installed outside
`~/.config/desktopticker/`, and everything degrades gracefully to plain
Qt behavior if `qdbus`/KWin/`journalctl` aren't available, e.g. on X11 or
a non-KDE compositor.

Dragging uses `QWindow::startSystemMove()` — Wayland's native,
compositor-assisted interactive move — which works identically on X11, so
there's no platform branching in the drag code itself; the KWin bridge is
only needed for the parts Wayland exposes no client API for at all. That
split came after ruling out a couple of other approaches: running under
XWayland (`QT_QPA_PLATFORM=xcb`) does let plain `move()` work, but XWayland
clients don't get the compositor's native per-frame throttling, which
showed up as visible scroll-animation judder. A hand-written
`LayerShellQt` binding (`nimqt` has none) got static anchored positioning
working, but dragging via repeated `setMargins()` stayed janky even
throttled to 60Hz — individual calls measured ~0.007ms, so it wasn't a
call-cost problem, something compositor-side and unmeasurable from the
client — and a full-screen anchored layer-shell surface (tried as a way
to avoid moving the surface at all) didn't render anything on screen on
this setup at all, confirmed with an isolated minimal spike outside the
app.

Getting the scroll animation to feel smooth took separate tuning:
delta-time-based movement with `Qt::PreciseTimer`, an interval derived
from the actual `QScreen::refreshRate()` rather than a hardcoded 16 ms,
and sub-pixel float positioning for the scrolled text. A flat 16 ms tick
(~62.5 Hz) looked close to right on a real 60 Hz display, but produced a
faint beat-frequency jitter in repaint timing even though the scrolled
position was numerically correct every tick. A separate attempt to drive
repaints off `QWindow::requestUpdate()` for true vsync alignment instead
of a timer turned out worse, not better: on this setup a plain raster
widget's `requestUpdate()` doesn't wait for a real compositor frame
callback at all, and fired roughly 184,000 times per second, pushing CPU
usage from ~9% to ~98%. Reverted in favor of the timer-based approach.

## Try it

```sh
chmod +x desktopticker
./desktopticker
```

Starts scrolling a default feed immediately; add your own via
**Settings...**. Best experience is KDE Plasma 6 on native Wayland — runs
elsewhere too, but position persistence, always-on-top, and
taskbar-hiding may not be honored outside that setup. MIT licensed.
