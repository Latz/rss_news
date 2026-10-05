# DesktopTicker: a Wayland-native news ticker, and what it took to get there

I built **DesktopTicker**, a small standalone desktop app that renders a
thin, frameless, translucent bar which continuously scrolls headlines from
RSS/Atom feeds across your screen — a classic TV-news-ticker, but for your
desktop. It's written in Nim, on top of Qt6, and it's built and tested
against KDE Plasma 6 running a native Wayland session.

## What it does

- Scrolls headlines from any number of RSS or Atom feeds, continuously,
  at a configurable speed.
- Frameless, translucent, always-visible bar — drag to move, grab an edge
  to resize.
- Hover a headline to pause scrolling and see its full summary as a
  tooltip; click it to open the link in your browser.
- New headlines (since the last refresh) are highlighted; optionally dim
  or remove headlines older than a configurable age.
- Hover reveals a hamburger menu (also on the tray icon): Refresh Now,
  Always on Top, Save Position, Settings (feeds, refresh interval, scroll
  speed, fonts, opacity — all applied live), and Quit.
- No taskbar icon — tray only. Settings and window position persist to
  `~/.config/desktopticker/config.json`.

Published as a ready-to-run compiled binary (MIT licensed) — no Nim
toolchain or build step required to use it.

## The interesting part: Wayland doesn't let you position your own window

This app replaces an old KDE Plasma plasmoid of the same name — a widget
that lived inside Plasma's panel/widget system. I rewrote it as a fully
standalone app, which meant solving a problem plasmoids get for free:
window positioning, "always on top," and hiding from the taskbar, done as
a normal top-level app window.

On X11 this is boring — normal Qt window flags and `move()` calls handle
all of it. On a native Wayland session, none of it works, and not because
of a missing feature: it's a deliberate protocol restriction. Wayland
compositors intentionally don't tell client applications their own window
position, and don't let clients set it either — a security/isolation
property of the protocol, not an oversight. As a direct consequence,
several Qt window hints that rely on this — "stays on top," "skip
taskbar" — silently do nothing on Wayland. No error, no exception, they
just don't take effect.

There's no portable, standard way around this. What there *is*, on KDE
specifically, is KWin's own scripting engine, exposed over D-Bus, which
has privileged `workspace` access to exactly this kind of
window/compositor state that ordinary client apps can't touch. So
DesktopTicker leans on that directly: at runtime, it generates a small
KWin script, injects it via `qdbus` (`org.kde.kwin.Scripting.loadScript`,
`.start`, then `.unloadScript` to clean up — a fresh random plugin name
per injection, so nothing stale ever gets reused), and asks KWin — which,
unlike the app itself, *is* allowed to know and set this state — to
position the window on startup and after a drag, keep it always-on-top,
and hide its taskbar entry, all on the app's behalf.

A few details turned out to matter, all found empirically rather than
documented anywhere obvious:

- Plasma 6's scripting API renamed things from Plasma 5 — it's
  `workspace.windowList()` and `window`, not the `clientList()`/`client`
  snippets that still turn up in older search results. The window is
  matched by `w.resourceClass == "desktopticker"`.
- Writing a new position must assign the whole `frameGeometry` object at
  once (`w.frameGeometry = {x, y, width, height}`); assigning individual
  fields like `w.frameGeometry.x` silently doesn't persist. Values read
  back out are floats and need rounding.
- **Reading state back out is the awkward direction.** An injected script
  has no file I/O, and there's no ready-made D-Bus callback path either,
  so the script `print()`s a nonce-tagged line, which lands in the
  systemd journal — under the unit `kwin_wayland_wrapper`, notably *not*
  `kwin_wayland`, which looks like the obvious name and just as
  plausibly looks like `print()` is silently disabled if you search the
  wrong one. The app greps the journal for its nonce; the full round
  trip measures roughly 155ms, comfortably fine to run synchronously from
  a menu click.
- "Always on top" needed its own separate fix beyond positioning:
  `WindowStaysOnTopHint` turned out to have no effect at all on this
  Wayland/KWin setup, confirmed by querying a running window's real
  `keepAbove` property via KWin scripting and finding it `false` even
  with the Qt flag set and the UI checkbox showing checked — same
  category of problem as position, a compositor-side decision the client
  can't make through Qt. Fixed by setting `w.keepAbove` directly through
  the same scripting bridge, which — unlike position — needs no window
  remap at all, since it's a live-settable property on an already-mapped
  window.

Nothing is installed outside `~/.config/desktopticker/`, and everything
degrades gracefully — falling back to plain Qt behavior, or simply not
applying — if `qdbus`, KWin, or `journalctl` aren't available, e.g. on
X11 or a non-KDE compositor. It's a KDE-specific workaround for a
KDE-specific gap, not a general Wayland solution, but it means the app
gets full desktop-integration behavior on the one compositor it's built
for, instead of silently degrading.

Dragging itself uses `QWindow::startSystemMove()` — Wayland's native,
compositor-assisted interactive move — rather than any client-side
repositioning during the drag. That call works identically on X11 and
Wayland, so there's no platform branching in the drag code at all; the
KWin scripting bridge is only needed for the parts Wayland doesn't expose
any API for. Landing on it ruled out a couple of other approaches first:
running under XWayland (`QT_QPA_PLATFORM=xcb`) does let plain `move()`
work, but XWayland clients don't get the compositor's native per-frame
throttling, which showed up as visible scroll-animation judder. A
hand-written `LayerShellQt` binding (`nimqt` ships none) got static
anchored positioning working, but dragging via repeated `setMargins()`
calls stayed janky even throttled to ~60Hz — individual calls measured
around 0.007ms, so it wasn't a call-cost problem, something compositor-
side and simply unmeasurable from the client side — and a variant that
anchored a layer-shell surface to all four screen edges (to avoid moving
the surface at all, drawing ticker content at an internal offset instead)
didn't render anything on screen whatsoever on this setup, confirmed with
an isolated minimal spike outside the app rather than blamed on app
complexity. Separately, `QOpenGLWidget` was tried in the hope GPU
rendering would help smoothness — a real hardware GL context came up
fine, but `WA_TranslucentBackground` never worked with it under any of
the three usual fixes (per-widget alpha buffer size, a global default
surface format set before `QApplication` construction, or nesting the GL
widget inside a translucent top-level widget instead of being the
top-level itself) — abandoned, and not a loss, since a few lines of
scrolling text at 60fps was never going to stress the CPU raster backend
anyway.

I also, later, spent a session on live in-drag visual feedback — an
accent-colored border that would show while dragging or resizing — and
ended up dropping the feature entirely rather than shipping it. Worth
mentioning because the dead end is more interesting than the feature
would have been: client-side repaint attempts never got the border to
render mid-drag at all, even though the paint call itself was confirmed
to run correctly before the compositor took over — KWin's native
interactive move/resize simply doesn't recomposite the dragged surface
from new client commits while the grab is active. Moving to
compositor-side rendering via the same KWin-scripting channel worked
better at first — `workspace.showOutline()`, the primitive KWin itself
uses for snap-preview outlines, does track a live client-triggered drag —
but its built-in position-transition animation is tuned for discrete
snap-preview jumps, not a continuously-moving target, and visibly lagged
behind a fast real drag with a trailing ghost artifact. The next idea,
spawning a custom overlay window from the script to bypass that
animation, hit a wall too: plain `.js` KWin scripts have no `Qt`/QML
context at all, and even a `.qml` declarative script (loaded via the
separate `loadDeclarativeScript` D-Bus method) could construct a
`Window` component that ran but never actually mapped on screen. The one
remaining option — briefly zeroing KDE's global animation-speed setting
for the duration of each drag — touches shared desktop-wide state, and
that's where the feature was dropped rather than pursued further.

Getting the scroll animation itself to feel smooth took some tuning too:
delta-time-based movement (not fixed per-tick pixel steps) with
`Qt::PreciseTimer`, an interval derived from the actual `QScreen::refreshRate()`
rather than a hardcoded 16 ms, and sub-pixel float positioning for the
scrolled text rather than truncating to integer pixels. All of these
mattered together — a flat 16 ms tick (~62.5 Hz) was close enough to a
real 60 Hz display to look almost right, but produced a faint
beat-frequency jitter in repaint timing even though the computed scroll
*position* was numerically correct on every tick. A follow-up attempt to
drive repaints off `QWindow::requestUpdate()` instead, chasing true
vsync-synced updates, turned out worse rather than better: on this setup
a plain raster widget's `requestUpdate()` doesn't wait for a real
compositor frame callback at all — it fired around 184,000 times per
second, sending CPU usage from a ~9% baseline to ~98%. Reverted back to
the timer-based approach.

## The build itself

DesktopTicker is Nim on top of Qt6 via `nimqt` (jerous86/nimqt), which
needed two patches to build against a current Qt (6.10.2 here), both
scripted into `scripts/setup-deps.sh` so a fresh machine just works:
`nimqt` vendors a stale copy of Verdigris (the meta-object-system shim
that makes Qt's signal/slot machinery usable from non-MOC languages) that
calls a 2-argument template form Qt 6.9+ removed, fixed by dropping in
current upstream Verdigris headers; and a top-level `nimqt_paths.nim`
`let` unconditionally shelled out to `qmake` on *every* program startup
even though only compile-time path resolution was ever used, fixed by
making it a lazily-evaluated proc instead so it's simply never invoked at
runtime.

## Try it

```sh
chmod +x desktopticker
./desktopticker
```

It starts scrolling a default feed immediately; add your own via
**Settings...** from the tray icon. Best experience is KDE Plasma 6 on
native Wayland — it runs elsewhere too, but position persistence,
always-on-top, and taskbar-hiding may not be honored outside that setup,
depending on your window manager/compositor. MIT licensed.
