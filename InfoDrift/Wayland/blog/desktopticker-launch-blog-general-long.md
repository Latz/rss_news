# Introducing DesktopTicker: a news ticker for your desktop

Remember the classic TV news ticker — that thin strip of scrolling
headlines along the bottom of the screen? I always liked the idea of
glancing at a strip like that without opening a browser tab. So I built
one for my desktop.

**DesktopTicker** is a small, standalone app for KDE Plasma that sits as a
thin, frameless, translucent bar and continuously scrolls headlines from
your RSS/Atom feeds across the screen. No browser tab, no notifications
interrupting you — just a quiet strip of headlines drifting by, wherever
on the screen you want it.

## What it does

- **Scrolls headlines from any number of RSS or Atom feeds**, continuously,
  at whatever speed you like.
- It's a **frameless, translucent, always-visible bar** — drag it anywhere,
  grab an edge to resize it.
- **Hover a headline** to pause the scroll and see the full summary as a
  tooltip; click it to open the story in your browser.
- **New headlines are highlighted** since your last refresh, so you can
  tell at a glance what's fresh. You can also dim or hide anything older
  than an age you set.
- A small hamburger menu (or the system tray icon) gives you **Refresh
  Now**, **Always on Top**, **Save Position**, and **Settings** — feeds,
  refresh interval, scroll speed, fonts, and opacity, all applied live as
  you tweak them.
- It stays out of your way: **no taskbar icon**, just a tray icon, and
  your settings and window position are remembered across restarts.

## Why I built it

I wanted something closer to ambient information than another app to
check. Feeds, RSS readers, and browser tabs all require you to actively go
look. A ticker just... is there, quietly scrolling, and you glance at it
when something catches your eye. It's a small, old-school idea, but it
turns out to still be a genuinely nice way to keep half an eye on the
news, a blog, or anything else with a feed.

Under the hood it's a fresh, standalone rewrite — DesktopTicker used to be
a KDE Plasma widget (a "plasmoid"), but I rebuilt it as its own app so it
doesn't depend on Plasma's widget system at all, and I could make dragging
and scrolling feel properly smooth. It's built with Qt6, and it was
specifically tuned to run well on modern Wayland desktops, which — if
you've used other "always on top" or draggable widgets on Wayland — is not
always a given.

## Getting it

DesktopTicker is published as a ready-to-run compiled binary — no
compiler or build step needed. Grab it, make it executable, and run it:

```sh
chmod +x desktopticker
./desktopticker
```

A tray icon appears, and it starts scrolling a default feed immediately.
Open **Settings...** from the tray icon to add your own feeds and make it
yours.

It's built and tested on KDE Plasma 6 with a native Wayland session; it
should still run elsewhere, though some of the finer window behavior
(always-on-top, taskbar hiding, remembered position) may not carry over
outside that setup.

DesktopTicker is MIT-licensed and free to use. If you try it, I'd love to
hear what you think.
