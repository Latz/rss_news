# InfoDrift

A small, standalone floating RSS/Atom news ticker for the Windows desktop:
a thin, frameless, translucent bar that continuously scrolls headlines
across the screen, like a classic TV news ticker.

Native Win32 + Direct2D/DirectComposition + WinHTTP, with the dialogs drawn by
a statically linked Dear ImGui over Direct3D 11 — no Qt, no .NET, no installer, no runtime
dependencies beyond Windows itself. Just one small `.exe`.

## Requirements

- Windows (built and tested on Windows 10/11, x64).

That's it — nothing else to install.

## Installation

Download `infodrift.exe` and run it. The ticker appears and starts
scrolling headlines immediately from a default feed until you configure
your own via the hamburger menu's **Settings...**.

## Features

- Scrolls headlines from any number of RSS or Atom feeds, continuously,
  at a configurable speed.
- Frameless, translucent, always-on-top (toggleable) bar — drag anywhere
  on it to move, grab the left/right edge to resize.
- Hover a headline to pause scrolling and see its full summary as a
  tooltip (which flips above or below the ticker as needed to always stay
  fully on-screen); click a headline to open its link in your default
  browser.
- Right-click a headline to save it to a **Read Later** list (or open it);
  the hamburger menu's **Saved Articles** box lets you open, remove, clear
  or export the saved headlines as Markdown.
- **Keyword alerts:** headlines matching a highlight keyword (in the title or
  the summary) are drawn in the highlight color. When one reaches the reading
  position the ticker holds for a few seconds (default 8, `alertHoldSecs`;
  0 = off) while a thin 1 px glow in the highlight color fades in and out
  around the bar (`alertGlow`). Keywords to exclude hide matching headlines.
- New headlines (since the last refresh) are highlighted in a different
  color; headlines older than a configurable age are dimmed, or optionally
  removed entirely instead.
- Optional "added at HH:mm" suffix next to each headline.
- Hover the ticker to reveal a hamburger menu with:
  - **Refresh Now** — fetch all feeds immediately.
  - **Always on Top** — toggle whether the ticker stays above other
    windows.
  - **Saved Articles (N)...** — the Read Later box with your saved
    headlines.
  - **Settings...** — two tabs, *General* (feed manager, refresh interval,
    scroll speed, items per feed, timestamps, always on top) and *Appearance*
    (font via the native Choose Font dialog, theme, opacity, dimming/removal
    of old headlines) — Apply previews changes live. **Advanced...** opens
    four more tabs: *Appearance* (custom colors), *Keywords* (highlight and
    exclude lists, whole-word matching), *Performance* (frame rate, pause
    options, alert hold/glow) and *System* (autostart, config export/import,
    network: user agent, proxy, parallel requests, timeout).
  - **Manage feeds...** (in Settings) — add, edit, delete and reorder feeds,
    test one or all of them, edit the global keyword lists, import/export OPML.
  - **Debug...** — a read-only window showing config file locations and
    each feed's current fetch/backoff status (last checked/succeeded, HTTP
    status, consecutive error/404 counts, disabled state), useful when a
    feed misbehaves; it can copy the report to the clipboard.
  - **Quit**.
- **Glass dialogs:** Settings, Advanced, Manage Feeds and Debug share one
  look — borderless, rounded, blurred-desktop surface drawn with Dear ImGui
  (`src/glassui`, `vendor/`), following the chosen theme. Contrast meets the
  WCAG/BITV minimums whatever the theme: text 7:1, secondary text 4.5:1,
  controls and their marks 3:1. Only the Windows pickers (color, font, file)
  and confirmation boxes stay native.
- No taskbar button, no system tray icon — just the floating bar itself.
- Settings, window position, and headline history all persist across
  restarts.

## Feed fetching

- Background, multi-threaded fetching grouped by host, with a politeness
  gap between requests to the same host — one slow or hanging feed never
  blocks the others.
- Conditional requests (ETag / If-Modified-Since) avoid re-downloading
  feeds that haven't changed; polling backs off adaptively for quiet
  feeds, and further backs off on errors, 429s, or 5xxs (honoring
  `Retry-After` when a server sends one).
- A feed that keeps returning 404/410 gets automatically disabled after a
  configurable number of consecutive misses.
- Handles gzip/deflate/Brotli-compressed responses and automatically
  transcodes non-UTF-8 charsets.
- Malformed feed XML (most commonly, an unescaped bare `&`) is repaired
  before parsing where possible, instead of just failing the feed.

## Configuration

Settings live in `%APPDATA%\infodrift\config.json`, written by the app
itself (via the Settings dialog, or by moving/resizing the ticker) — you normally
shouldn't need to hand-edit it, but it's plain JSON if you do. More
files in the same folder track state between runs: `seen.json` (which
headlines have already been shown, so a restart doesn't re-highlight
everything as "new"; the alert options are `alertHoldSecs` and `alertGlow` in
`config.json`), `read_later.json` (the Read Later list) and
`feedstate.json` (each feed's ETag/backoff state).

InfoDrift was formerly called Midashigawa: on the first start it moves an
existing `%APPDATA%\midashigawa` folder to `%APPDATA%\infodrift` and renames
an autostart entry, so settings and history carry over.

## Building from source

Requires [Nim](https://nim-lang.org/) >= 2.0.0 with its bundled MinGW (g++ is
needed: Dear ImGui is C++, compiled into the exe; it uses the system's
`d3dcompiler_47.dll` at run time). Dear ImGui is the shared copy in `../../common/Windows/glassui/vendor/imgui`
(MIT, see its `LICENSE.txt`); the glass dialog layer is `src/glassui`.

```sh
nimble install   # fetches winim, zippy, brotli
nimble build      # or: build-release.bat, for the smallest optimized binary
nimble test        # unit tests plus GUI/integration tests (needs a Windows desktop session)
python tools/coverage.py   # line coverage of src/ by the tests (gcov via Nim's bundled gcc)
```

See `infodrift.nimble` for the full task list.

## License

MIT
