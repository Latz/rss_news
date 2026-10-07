# Midashigawa

A small, standalone floating RSS/Atom news ticker for the Windows desktop:
a thin, frameless, translucent bar that continuously scrolls headlines
across the screen, like a classic TV news ticker.

Native Win32 + Direct2D/DirectComposition + WinHTTP — no Qt, no .NET, no installer, no runtime
dependencies beyond Windows itself. Just one small `.exe`.

## Requirements

- Windows (built and tested on Windows 10/11, x64).

That's it — nothing else to install.

## Installation

Download `midashigawa.exe` and run it. The ticker appears and starts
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
- New headlines (since the last refresh) are highlighted in a different
  color; headlines older than a configurable age are dimmed, or optionally
  removed entirely instead.
- Optional "added at HH:mm" suffix next to each headline.
- Hover the ticker to reveal a hamburger menu with:
  - **Refresh Now** — fetch all feeds immediately.
  - **Always on Top** — toggle whether the ticker stays above other
    windows.
  - **Settings...** — feeds, refresh interval, scroll speed, font (via the
    native Choose Font dialog), dimming/removal of old headlines, opacity,
    and more — Apply previews changes live.
  - **Debug...** — a read-only window showing config file locations and
    each feed's current fetch/backoff status (last checked/succeeded, HTTP
    status, consecutive error/404 counts, disabled state), useful when a
    feed misbehaves.
  - **Quit**.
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

Settings live in `%APPDATA%\midashigawa\config.json`, written by the app
itself (via the Settings dialog, or by moving/resizing the ticker) — you normally
shouldn't need to hand-edit it, but it's plain JSON if you do. Two more
files in the same folder track state between runs: `seen.json` (which
headlines have already been shown, so a restart doesn't re-highlight
everything as "new") and `feedstate.json` (each feed's ETag/backoff
state).

## Languages

The interface is available in English and German (built into the exe). The language follows
the Windows display language by default; change it under *Settings → Advanced… → System &
Integration → Language*. More languages are plain gettext `.po` files in a `lang` folder next to
the exe or in `%APPDATA%\midashigawa\lang` — no rebuild needed. See `Translating.md`.

## Building from source

Requires [Nim](https://nim-lang.org/) >= 2.0.0.

```sh
nimble install   # fetches winim, zippy, brotli
nimble build      # or: build-release.bat, for the smallest optimized binary
nimble test        # unit tests plus GUI/integration tests (needs a Windows desktop session)
python tools/coverage.py   # line coverage of src/ by the tests (gcov via Nim's bundled gcc)
```

See `midashigawa.nimble` for the full task list.

## License

MIT

## Feed daemon (optional)
With the feeddaemon running (`feeddaemon/Windows`, `app_id` `midashigawa`) the ticker reads the articles it delivers into
`%APPDATA%\midashigawa\feeds.db` and acknowledges them; without it the own feedcore fetch runs as before. Every tooltip
ends with the active way, a switch is announced briefly under the ticker, the Debug window and the feed manager's Status column
show the daemon's per-feed state. `config.json`: `"feedDaemon": "never"` turns the search off.
Details: `common/Windows/feeddaemonclient/README.md`. Extra test: `tests/test_daemon.nim`.
