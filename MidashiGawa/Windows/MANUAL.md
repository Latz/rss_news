# Midashigawa — User Manual

This is a step-by-step guide to using Midashigawa. For a quick feature
overview and build instructions, see [README.md](README.md).

## First run

Run `midashigawa.exe`. A thin, translucent bar appears near the top-left
of your screen (or wherever it was left last time) and immediately starts
scrolling headlines from a default feed. There's no setup wizard and no
window chrome — configure it from the hamburger menu (see below).

## Reading the ticker

- Headlines scroll continuously from right to left across the bar, each
  preceded by its feed's name in bold.
- A headline that's new since the last refresh is shown in a highlight
  color; once it ages past the configured threshold it's either dimmed or
  dropped entirely, depending on your Settings (see below).
- **Hover a headline** to pause scrolling and see its full summary in a
  tooltip. The tooltip automatically appears above or below the ticker,
  whichever keeps it fully on-screen — you don't need to worry about the
  ticker being near a screen edge.
- **Click a headline** to open its link in your default browser.

## Moving and resizing

- **Drag** anywhere on the bar (except a headline, which would open its
  link instead) to move it.
- **Grab the left or right edge** (about 6 pixels wide) and drag to
  resize its width.
- Moving or resizing saves the new position/size automatically.

## The hamburger menu

Hover anywhere on the ticker; a small hamburger icon (☰) appears at its
left edge. Click it to open the menu:

| Item | What it does |
|---|---|
| **Refresh Now** | Fetches every feed immediately, ignoring their normal schedule. |
| **Always on Top** | Toggles whether the ticker stays above other windows. Checked = on. |
| **Settings...** | Opens the Settings dialog (below). |
| **Debug...** | Opens the Debug window (below). |
| **Quit** | Closes Midashigawa. |

There is no taskbar button, no system tray icon, and no title bar with a
close button — **Quit is the only way to close the app.** Quitting also
saves the current position automatically.

## Settings

Opened from the hamburger menu's **Settings...**. Fields:

- **Feeds** — the **Manage Feeds...** button opens the feed manager:
  - The list shows, per feed, an *Enabled* checkbox (a turned-off feed is
    neither fetched nor shown), its *Display Name* (your custom name, else the feed's own channel title once it
    has been fetched or tested, else the URL), its *URL* and its last
    *Status* ("OK", "404 Not Found", "Not a valid feed", "Connection
    failed", or "Untested"). The status is updated by every refresh and by
    the test buttons.
  - **Add...** / **Edit...** ask for a feed URL and an optional display name.
    A display name replaces the feed's own title as the bold prefix in front
    of its headlines.
  - **Delete** removes the selected feed.
  - **Test Selected** / **Test All** request the feed(s) in the background
    and update the *Status* column live.
  - **Move Up** / **Move Down** change the order; that is also the order of
    the feeds in the ticker.
  - **OK** keeps the changes (they are saved with Settings' OK/Apply),
    **Cancel** discards them.
- **Refresh interval (min)** — how often feeds are checked *at minimum*.
  Feeds that haven't changed in a while get checked less often than this
  automatically (adaptive backoff); this sets the baseline.
- **Scroll speed (px/sec)** — how fast headlines move across the bar.
- **Max items per feed** — caps how many of a feed's newest headlines are
  shown at once.
- **Min items per feed** — each feed always keeps its newest N headlines
  (default 3), even when they are older than the "Remove old items" cutoff,
  so the ticker never runs empty. 0 turns this off. Each feed can override
  the value in its Edit Feed dialog (blank = use this setting).
- **Font** — click **Change...** to pick the family and size used
  for headlines (the tooltip's own text size doesn't change with this).
- **Dim after: … days … hours** — together, the age at which a headline
  is considered "old" (added together, so e.g. 1 day + 12 hours = 36
  hours).
- **Opacity** — the bar's background transparency; text stays fully
  opaque regardless. Dragging the slider previews live.
- **Remove old items** — off (default): old headlines stay but are
  dimmed. On: old headlines disappear from the ticker entirely instead.
- **Theme** — *System Default* follows the Windows light/dark app mode;
  *Dark Minimal*, *Paper & Ink* and *Cyberpunk* are fixed colour sets;
  *Custom* uses your own colours from Advanced. Picking a preset copies its
  colours into the custom fields (so you can start from it), and changing
  a colour in Advanced switches Theme to *Custom*. The theme applies to the
  ticker, the Settings/Debug windows and the hamburger menu, and previews
  live (Cancel undoes it).
- **Timestamp display** — none, the time a headline was first seen, or the
  time its feed published it, e.g. "(14:32)", after its title.
- **Always on top** — same setting as the hamburger menu's toggle.

### Advanced...

The **Advanced...** button (bottom left) opens a second window:

- **Custom Colors** — background, text and accent/hover colour (native
  colour picker). Changing one switches Theme to *Custom*.
- **Network & Fetching** — the *User agent* sent with requests, an *HTTP
  proxy* (`host:port`; empty uses the Windows setting), the number of
  *Parallel requests* (feeds of the same host are still fetched one after
  another) and the *Feed timeout (sec)*.
- **Performance & Rendering** — *Max frame rate* (0 = the display's
  rate), and whether the ticker pauses while the mouse is over a headline
  or while a fullscreen application is running.
- **System & Integration** — *Start automatically with Windows*, and
  **Export Config...** / **Import Config...** to save or load all
  settings as a JSON file (the window position and size are not imported;
  press OK in Settings to apply an import).

**OK** saves and closes; **Apply** saves without closing (so you can keep
tweaking and watch the ticker update live); **Cancel** discards any
unsaved changes and closes.

## Debug window

Opened from the hamburger menu's **Debug...**. A read-only window showing:

- Where your config, seen-headlines, and feed-state files live on disk.
- Every configured feed's current status: last checked/succeeded time,
  last HTTP status code, consecutive error/404 count, and whether it's
  been auto-disabled.
- For feeds using "Remove old items", how long until each currently
  visible headline would be removed (and which headlines were already
  hidden as too old).

Use this to figure out why a feed isn't showing headlines — a wrong URL,
a feed that's been failing repeatedly, or one that's been auto-disabled
after too many 404s.

## Where your data is stored

Everything lives in `%APPDATA%\midashigawa\` as plain JSON:

- `config.json` — your settings and the ticker's saved position.
- `seen.json` — which headlines have already been shown, so restarting
  the app doesn't re-highlight everything as "new".
- `feedstate.json` — per-feed fetch bookkeeping (ETags, error counts,
  next-check time).

To fully reset Midashigawa to defaults, close it and delete this folder.

## Troubleshooting

- **A feed shows nothing.** Open **Debug...** and check that feed's
  status — a non-2xx HTTP status, a rising error count, or "disabled"
  tells you why.
- **The ticker vanished after unplugging a monitor.** It falls back to
  the primary monitor automatically the next time it starts, near the
  top-left — just relaunch it if it's still running invisibly, or check
  behind other windows if "Always on Top" was off.
- **A feed just added isn't showing headlines yet.** Saving Settings
  triggers an immediate fetch of anything new/changed, so this should be
  rare; use **Refresh Now** if you don't want to wait.
