# ReleaseRadar

Software release and changelog monitor for the Windows system tray (Nim + Direct2D/DirectWrite, no UI framework).
It follows release feeds (GitHub releases/tags, GitLab tags, Steam patch notes, WordPress plugin feeds, any RSS/Atom),
tags every release **SECURITY / BREAKING / FEATURE / BUGFIX** and shows what is new in a keyboard-driven drawer.

## Use

* `releaseradar.exe` starts in the tray (one instance). Left click or **Ctrl+Alt+R** opens the drawer; right click opens the menu:
  *Open drawer*, *Tracked Apps* (check/uncheck an app, *Edit feeds.txt…*), *Check Now*, *Mark all as seen*, *Quit*.
* The icon turns amber with a red dot while releases are pending; a balloon announces new SECURITY / BREAKING releases.
* Tracked feeds: `%APPDATA%\ReleaseRadar\feeds.txt`, one URL per line, optionally followed by a name (created with examples on first run;
  edits are picked up by *Check Now* and the periodic check). Removing a line does not delete an app: uncheck it in the menu.
* A newly added feed shows only its newest 3 releases as pending; the older history is stored as already seen.

| key (drawer) | |
|---|---|
| Up/Down, PgUp/PgDn, Home/End | select (mouse wheel scrolls) |
| Enter | open the release page (download assets) and mark it seen |
| D | open the diff against the previous release (GitHub/GitLab compare page; otherwise the release page) |
| Right / Tab, Left / Backspace | detail view with the full changelog / back |
| Space, Delete | mark seen · **A** mark all seen · **H** history |
| 1 2 3 4 | filter SECURITY, BREAKING, FEATURE, BUGFIX (several = union) |
| Esc | back / close (the drawer also closes when it loses focus) |

Settings (`%APPDATA%\ReleaseRadar\config.json`, all optional): `intervalMin` (30), `feedDaemon` (`never` | `auto`, default `never`),
`hotkeyMod`/`hotkeyVk` (Ctrl+Alt+R; vk 0 = no hotkey), `keepDays` (120, seen releases older than this are pruned), `notify` (true).

## Where the releases come from

By default its own fetch (feedcore + WinHTTP). With `feedDaemon: auto` it uses the **feed daemon** when it runs
(`common/Windows/feeddaemonclient`, app id `releaseradar`, delivery in `%APPDATA%\ReleaseRadar\feeds.db`, acknowledged after the rows
are committed). Both produce the same guid, so switching never duplicates. The tray tooltip names the active way.
**Not recommended:** the daemon keeps articles only 30-60 days and marks everything it fetched as seen, so releases of slow projects
are lost for good (the program then shows no data); the own fetch is the default for that reason.

* The daemon only delivers `echochamber` into `matrix.db`; every other app gets the generic `feeds.db`, so ReleaseRadar reads that
  and keeps its own `releaseradar.db` (apps, releases, tags, seen flag; WAL).
* In daemon mode the daemon's retention applies (`retention_days`, default 30, max 60): a project whose last release is older than
  that shows nothing until its next release. The own fetch (`feedDaemon: never`) keeps the feed's whole history.

## Classification (`src/rr/classify.nim`)

Title and body are lower-cased once and searched for keywords with word-boundary checks (`prefix` does not match `fix`; `fix*` is a stem).
A release can carry several tags; the most urgent (SECURITY > BREAKING > FEATURE > BUGFIX) colours the card. Following the spec example,
"memory leak" counts as SECURITY. HTML bodies are reduced to text first.

## Layout

| | |
|---|---|
| `src/releaseradar.nim` | tray, message loop, timers, hotkey, feed link, own-fetch thread, `--selftest` |
| `src/rr/classify.nim`, `links.nim` | classifier, HTML stripping, version detection; diff URLs, `owner/repo` names (pure) |
| `src/rr/store.nim`, `db.nim`, `config.nim` | SQLite through `winsqlite3.dll` (Windows 10+, no SQLite DLL to ship), settings |
| `src/rr/ingest.nim` | daemon rows / own fetch -> store, `feeds.txt` |
| `src/rr/view.nim` | drawer view model: filter, selection, scroll, geometry, hit test, keys (pure, unit-tested) |
| `src/rr/drawer.nim`, `win32/` | borderless popup, `ID2D1HwndRenderTarget` + DirectWrite (COM bindings via vtable indices, shared with Myzel-Reader) |
| `src/rr/tray.nim` | `Shell_NotifyIconW`, generated icons, menu |

The drawer window is created once (hidden) and repaints only after input or new data. Run `releaseradar.exe --selftest` (a non-release
build has a console) to print the open latency; `--shot file.bmp [--detail]` saves a screenshot. `-d:rrTrace` plus the `RR_TRACE`
environment variable writes a timing trace.

## Build and test

    nim c -d:release -o:releaseradar.exe src/releaseradar.nim     # GUI subsystem, -d:danger --opt:speed
    nimble test                                                    # classify, store, ingest, view model

Needs Nim >= 2.0, winim, zippy, brotli (feedcore). Compiled with MinGW gcc.

## Measured (Windows 10, RDP session, this repo's machine)

* Idle: 0 CPU, working set 2-3 MB (trimmed 3 s after activity; 14 MB committed), 12-15 threads of which the feed link and WinHTTP pool are idle.
* Drawer open after idle: 9-21 ms from `show` to the first presented frame, of which 3-6 ms is painting; the rest is the window manager's
  show (RDP at ~30 Hz is the floor here). The very first open after start is slower (~85-110 ms: DirectWrite font warm-up).
