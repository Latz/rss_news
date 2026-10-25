# DesktopTicker

> **System note:** DesktopTicker is developed against and tested on **KDE
> Plasma 6 running a native Wayland session (KWin)**. Window positioning,
> "Always on Top", and hiding the taskbar icon rely on the compositor
> directly — regular Qt APIs for these don't work on Wayland at all, so
> DesktopTicker talks to KWin's own scripting engine instead (see
> [How it positions itself on Wayland](#how-it-positions-itself-on-wayland)
> below). On other setups the app still runs — a plain X11 window manager,
> or any other Wayland compositor, is expected to work for basic
> scrolling/feeds — but position persistence, always-on-top, and the
> taskbar-hiding behavior fall back to plain Qt and may or may not be
> honored, depending on that window manager/compositor. It has not been
> tested on GNOME, other Wayland compositors, or plain X11 window managers.

## Requirements

DesktopTicker is published as a ready-to-run compiled binary — no Nim
toolchain, compiler, or build step needed to use it. To run it, you need:

- **KDE Plasma 6, native Wayland session** — see the system note above;
  this is what it's built and tested against.
- **Qt6 runtime libraries** (Widgets, Core, Gui) installed on your system
  — normally already present on a Plasma 6 desktop.
- **`qdbus6`** (or `qdbus`) **and `journalctl`** — used for the KWin
  scripting bridge described below. Both are normally already present on
  a Plasma system; nothing extra needs to be installed for them.

## Installation

Download the `desktopticker` binary, make it executable, and run it:

```sh
chmod +x desktopticker
./desktopticker
```

A system tray icon appears; DesktopTicker starts scrolling headlines
immediately using a default feed until you configure your own via the
tray icon's **Settings...**.

A small, standalone floating RSS/Atom news ticker for the desktop: a thin,
frameless, translucent bar that scrolls headlines across the screen,
similar to a classic TV news ticker.

## Features

- Scrolls headlines from any number of RSS or Atom feeds, continuously,
  at a configurable speed.
- Frameless, translucent, always-visible bar — drag to move, grab an edge
  to resize.
- Hover a headline to pause scrolling and see its full summary as a
  tooltip; click it to open the link in your browser.
- New headlines (since the last refresh) are highlighted in a different
  color; optionally dim or remove headlines older than a configurable age.
- Hover the ticker to reveal a hamburger menu (also available from a
  system tray icon) with:
  - **Refresh Now** — fetch all feeds immediately.
  - **Always on Top** — toggle whether the ticker stays above other
    windows.
  - **Save Position** — persist the ticker's current position/size.
  - **Settings...** — feeds, refresh interval, scroll speed, fonts,
    opacity, and more, applied live as you edit.
  - **Quit**.
- No taskbar icon — runs from the system tray only.
- Settings and window position persist across restarts
  (`~/.config/desktopticker/config.json`).

## Configuration

Settings live in `~/.config/desktopticker/config.json`, written by the app
itself (via the Settings dialog, or "Save Position") — you normally
shouldn't need to hand-edit it, but every field is plain JSON if you do.
A separate `seen.json` in the same directory tracks which headlines have
already been shown, so a restart doesn't re-highlight everything as "new".

## How it positions itself on Wayland

On native Wayland, an application is never told its own window's position
and cannot reposition itself — this is a deliberate protocol restriction,
not a bug, and it also means several ordinary Qt window flags/hints (e.g.
"stays on top", "skip taskbar") silently do nothing there either. KDE's
KWin compositor exposes a scripting engine over D-Bus with privileged
access to exactly this kind of window state, so DesktopTicker generates a
small KWin script at runtime, injects it via `qdbus`, and asks KWin to do
these things on its behalf — position on startup and after a drag,
"always on top", and hiding the taskbar entry. Nothing is installed
outside your `~/.config/desktopticker/` directory, and everything
degrades gracefully (falls back to plain Qt behavior, or simply doesn't
apply) if `qdbus`/KWin/`journalctl` aren't available, e.g. on X11 or a
non-KDE compositor.

## Development

Building from source isn't necessary to use DesktopTicker. If you want to
build it yourself or contribute, see [README-dev.md](README-dev.md).

## License

MIT
