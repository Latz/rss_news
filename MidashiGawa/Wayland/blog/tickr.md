# DesktopTicker vs. classic TICKR: what's new

[TICKR](https://www.open-tickr.net) is the classic open-source desktop
news ticker DesktopTicker takes its inspiration from — a native Linux app
written in C with GTK+, libxml2, GnuTLS, and libfribidi (with a Windows
port via MinGW), GPL-licensed, that scrolls RSS feed headlines across the
screen. DesktopTicker keeps the core idea — a scrolling ticker bar for
RSS/Atom feeds — but is a ground-up rewrite (Nim + Qt6, MIT-licensed)
aimed specifically at a modern KDE Plasma / Wayland desktop, with a
number of enhancements over TICKR's feature set.

## Enhancements

- **Native Wayland support**, not just X11/XWayland. TICKR predates
  Wayland and relies on plain GTK+ windowing, which doesn't get window
  positioning, "always on top," or taskbar-hiding on a native Wayland
  session. DesktopTicker solves this on KDE specifically by driving
  KWin's own D-Bus scripting engine at runtime to get all three working
  properly — see the [technical write-up](desktopticker-launch-blog-technical-long.md)
  for how.
- **Frameless, translucent bar** with a proper always-on-top overlay
  presentation, rather than a bordered GTK+ window.
- **Live-editable settings** — feeds, refresh interval, scroll speed,
  fonts, and opacity all apply immediately as you change them in the
  Settings dialog, no restart or explicit "apply" step needed.
- **New-headline highlighting** — headlines that appeared since the last
  refresh are visually marked, so you can tell what's fresh at a glance,
  something TICKR's plain scroll doesn't distinguish.
- **Configurable headline aging** — headlines older than a set age can be
  automatically dimmed or removed from the scroll entirely, keeping the
  ticker from accumulating stale items.
- **Hover-to-pause with full-summary tooltip** — hovering a headline
  pauses scrolling and shows the feed item's full summary as a tooltip,
  rather than only the truncated scrolling title.
- **System tray only, no taskbar entry** — DesktopTicker hides itself
  from the taskbar entirely (again via the KWin bridge on Wayland) and
  is controlled from a tray icon and an in-ticker hamburger menu.
- **Persisted window position and settings** across restarts
  (`~/.config/desktopticker/config.json`), including drag-to-move and
  edge-resize, both smooth via Wayland's native
  `QWindow::startSystemMove()`/resize rather than manual window-manager
  hints.
- **Ships as a single ready-to-run binary** — no GTK+/libxml2/GnuTLS/
  libfribidi runtime dependency chain to install; only Qt6 runtime
  libraries, which are already present on a Plasma 6 desktop.

## What carries over

The fundamentals TICKR established are unchanged: any number of RSS/Atom
feeds, configurable scroll speed and refresh interval, click a headline
to open it in your browser, and free/open-source licensing (MIT instead
of TICKR's GPL).
