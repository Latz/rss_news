# Introducing DesktopTicker: a news ticker for your desktop

Remember the classic TV news ticker — that thin strip of scrolling
headlines along the bottom of the screen? I built one for the desktop.

**DesktopTicker** is a small app for KDE Plasma that sits as a thin,
frameless, translucent bar and continuously scrolls headlines from your
RSS/Atom feeds across the screen. No browser tab, no notifications — just
a quiet strip of headlines drifting by wherever you want it.

- Scrolls any number of RSS/Atom feeds at a configurable speed.
- Drag to move, grab an edge to resize.
- Hover a headline to pause and see the full summary; click to open it.
- New headlines are highlighted; older ones can auto-dim or hide.
- Lives in the system tray only — no taskbar icon.
- Settings and window position persist across restarts.

It's a standalone rewrite of an old KDE Plasma widget, built with Qt6 and
tuned to run smoothly on modern Wayland desktops.

## Getting it

```sh
chmod +x desktopticker
./desktopticker
```

It starts scrolling a default feed immediately — add your own via
**Settings...** from the tray icon. Built and tested on KDE Plasma 6 with
native Wayland. MIT-licensed and free to use.
