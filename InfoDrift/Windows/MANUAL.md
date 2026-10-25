# InfoDrift — User Manual

This is a step-by-step guide to using InfoDrift. For a quick feature
overview and build instructions, see [README.md](README.md).

## First run

Run `infodrift.exe`. A thin, translucent bar appears near the top-left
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
- **Right-click a headline** for a menu: *Save to Read Later* (the headline
  flashes briefly to confirm) or *Open in Browser*. Right-clicking anywhere
  else opens the hamburger menu.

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
| **Saved Articles (N)...** | Opens the Read Later box with your N saved headlines: click a card to open it (it is then removed from the list; entries stay saved until you click them), *Export* writes the list as a Markdown file. Esc or clicking elsewhere closes the box. |
| **Settings...** | Opens the Settings dialog (below). |
| **Debug...** | Opens the Debug window (below). |
| **Quit** | Closes InfoDrift. |

There is no taskbar button, no system tray icon, and no title bar with a
close button — **Quit is the only way to close the app.** Quitting also
saves the current position automatically.

## Settings

Opened from the hamburger menu's **Settings...**. Settings, Advanced, Manage
Feeds and Debug are drawn in the same glass style (rounded, borderless,
blurred desktop behind), follow the chosen theme, and keep their text readable
at any theme (text 7:1, secondary text 4.5:1, controls 3:1 contrast). Drag a
dialog by its title bar; **Esc** or the ✕ closes it like Cancel.

Two tabs:

**General**

- **Manage feeds...** — opens the feed manager (below).
- **Refresh interval (min)** — how often feeds are checked *at minimum*.
  Feeds that haven't changed in a while get checked less often than this
  automatically (adaptive backoff); this sets the baseline.
- **Scroll speed (px/sec)** — how fast headlines move across the bar.
- **Max items per feed** — caps how many of a feed's newest headlines are
  shown at once.
- **Min items per feed** — each feed always keeps its newest N headlines
  (default 3), even when they are older than the "Remove old items" cutoff,
  so the ticker never runs empty. 0 turns this off. Each feed can override
  the value in its Edit Feed dialog (0 = use this setting).
- **Timestamp display** — none, the time a headline was first seen, or the
  time its feed published it, e.g. "(14:32)", after its title.
- **Always on top** — same setting as the hamburger menu's toggle.

**Appearance**

- **Font** — **Change...** opens the Windows font picker for the family and
  size used for headlines (the tooltip's own text size doesn't change).
- **Theme** — *System Default* follows the Windows light/dark app mode;
  *Dark Minimal*, *Paper & Ink*, *Cyberpunk*, *Solarized Dark*,
  *Solarized Light*, *Nord*, *Dracula* and *Gruvbox* are fixed colour sets;
  *Custom* uses your own colours from Advanced. Picking a preset copies its
  colours into the custom fields (so you can start from it), and changing
  a colour in Advanced switches Theme to *Custom*. The theme applies to the
  ticker, all dialogs and the hamburger menu, and previews live (Cancel
  undoes it).
- **Opacity** — the bar's background transparency; text stays fully
  opaque regardless. Dragging the slider previews live.
- **Dim after: … days … hours** — together, the age at which a headline
  is considered "old" (added together, so e.g. 1 day + 12 hours = 36
  hours).
- **Remove old items** — off (default): old headlines stay but are
  dimmed. On: old headlines disappear from the ticker entirely instead.

**OK** saves and closes; **Apply** saves without closing ("Applied ✓" shows
in the status line, so you can keep tweaking and watch the ticker update
live); **Cancel** discards any unsaved changes and closes. **Advanced...**
(bottom left) opens the Advanced settings (below).

### Manage feeds

- The list shows, per feed, an *On* checkbox (a turned-off feed is neither
  fetched nor shown), its *Display name* (your custom name, else the feed's
  own channel title once it has been fetched or tested, else the URL), its
  *URL* and its last *Status* ("OK", "404 Not Found", "Not a valid feed",
  "Connection failed", or "Untested"). The status is updated by every
  refresh and by the test buttons. Click a row to select it.
- **Add** / **Edit** open a dialog for the feed URL (a bare domain gets
  `https://`), an optional display name (it replaces the feed's own title as
  the bold prefix in front of its headlines), per-feed exclude and highlight
  keywords, a refresh-interval override and a minimum of always-kept
  headlines. A duplicate or invalid URL is refused with a message in the
  dialog.
- **Delete** removes the selected feed (after a confirmation).
- **Up** / **Down** change the order; that is also the order of the feeds in
  the ticker.
- **Test selected** / **Test all** request the feed(s) in the background and
  update the *Status* column live.
- **Global filters...** (exclude) and **Highlight keywords...** edit the two
  global keyword lists, one keyword per line or comma-separated.
- **Import OPML...** adds the feeds of an OPML file (URLs already present
  are skipped and counted); **Export OPML...** writes the list to one.
- **OK** keeps the changes (they are saved with Settings' OK/Apply),
  **Cancel** discards them.

### Keyword filters

Headlines can be hidden or highlighted by keyword, matched against the
headline title and summary (case-insensitive, umlauts included):

- **Global** — the *Keywords* tab of Advanced (or *Global filters...* and
  *Highlight keywords...* in Manage feeds) holds an *exclude* and a
  *highlight* list, one keyword per line or comma-separated. They apply to
  every feed.
- **Per feed** — the Add/Edit Feed dialog has *Exclude keywords* and
  *Highlight keywords* fields that apply to that feed only. Global and
  per-feed lists are combined.
- **Exclude** removes matching headlines from the ticker; **Highlight** shows
  them in the highlight colour.
- **Match whole words only** (Advanced, *Keywords* tab) — "art" then no
  longer matches "cartoon".
- **Alerts:** when a highlighted headline reaches the reading position
  (about a sixth of the way in from the left), scrolling holds for
  `alertHoldSecs` seconds (default 8, 0 = off) and a thin 1 px glow in the
  highlight colour fades in and out around the ticker (`alertGlow`, default
  on). Both are set in Advanced's *Performance* tab.

### Advanced...

The **Advanced...** button opens a second window with four tabs:

- **Appearance** — *Custom colors*: background, text, accent/hover and
  highlight (each swatch with a **Change...** button that opens the Windows
  colour picker). Changing background, text or accent switches Theme to
  *Custom*; the highlight colour applies in every theme.
- **Keywords** — the *highlight* and *exclude* lists and *Match whole words
  only* (see Keyword filters).
- **Performance** — *Max frame rate* (0 = the display's rate), whether the
  ticker pauses while the mouse is over a headline or while a fullscreen
  application is running, and the keyword alerts: *Hold highlighted headline
  (sec)* and *Glow around the ticker*.
- **System** — *Start with Windows*; **Export config...** / **Import
  config...** to save or load all settings as a JSON file (the window
  position and size are not imported; press OK here and in Settings to apply
  an import); and *Network & fetching*: the *User agent* sent with requests,
  an *HTTP proxy* (`host:port`; empty uses the Windows setting), the number
  of *Parallel requests* (feeds of the same host are still fetched one after
  another) and the *Feed timeout (sec)*.

**OK** hands the values back to Settings (they are saved with its OK/Apply);
**Cancel** discards them. Out-of-range numbers are corrected (parallel
requests 1–16, frame rate 0 or 10–240, hold 0–60 s).

## Debug window

Opened from the hamburger menu's **Debug...**. A read-only window showing:

- Where your config, seen-headlines, and feed-state files live on disk.
- Every configured feed's current status: last checked/succeeded time,
  last HTTP status code, consecutive error/404 count, and whether it's
  been auto-disabled.
- For feeds using "Remove old items", how long until each currently
  visible headline would be removed (and which headlines were already
  hidden as too old).

The report refreshes itself while the window is open and scrolls to its end;
**Refresh** reloads it by hand and **Copy** puts it on the clipboard (handy
for a bug report). The window has a fixed size.

Use this to figure out why a feed isn't showing headlines — a wrong URL,
a feed that's been failing repeatedly, or one that's been auto-disabled
after too many 404s.

## Where your data is stored

Everything lives in `%APPDATA%\infodrift\` as plain JSON:

- `config.json` — your settings and the ticker's saved position.
- `seen.json` — which headlines have already been shown, so restarting
  the app doesn't re-highlight everything as "new".
- `read_later.json` — the Read Later list.
- `feedstate.json` — per-feed fetch bookkeeping (ETags, error counts,
  next-check time).

To fully reset InfoDrift to defaults, close it and delete this folder.

(InfoDrift was formerly called Midashigawa. On the first start it moves an
existing `%APPDATA%\midashigawa` folder to `%APPDATA%\infodrift` and renames
the autostart entry, so your settings, history and Read Later list carry over.)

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
