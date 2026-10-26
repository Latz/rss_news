# EchoChamber (Linux)

Story comparison for RSS/Atom feeds (Nim, GTK 4, Cairo/Pango): articles about the same event from >= 2 publishers form a story,
every article has a tone (sceptical -1 .. optimistic +1) and a fact density (opinion 0 .. data 1), scored offline from title and teaser.
The application logic (scoring, clustering, storage, worker, drawing code) is shared with the Windows version in `../common`;
this directory holds only the GTK window, the Cairo/Pango drawing backend and the platform glue
(`src/gfx.nim`, `src/platform.nim`, `src/settingsdlg.nim`; the SQLite binding is the shared `common/sqlite`).

Build: `nimble build_release` (or `nim c -o:build/echochamber src/echochamber.nim`). Tests: `nimble test`. Install: `nimble install_user`.
Build requirements (pkg-config): `libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev`; at run time also `libsqlite3.so.0`.

- Data: `$XDG_DATA_HOME/echochamber` (`~/.local/share/echochamber`; override with `ECHOCHAMBER_DATA=<dir>`): `feeds.json`, `settings.json`,
  `matrix.db` (articles, scores, clusters, reading log), `usage.json`, `titles.json`.
- Fetching goes through the feeddaemon when it runs (local socket or an external one over HTTP), otherwise through feedcore
  (`"feedDaemon": "never"` in `settings.json` keeps it off the daemon).
- The window follows the desktop's light/dark scheme (polled every 2 s). Wayland and X11 alike; no X11-specific code.
  There is no frosted-glass effect (a Windows feature): the window is opaque.

## Use
Left: one row per story, most divided coverage first, with a sceptical..optimistic scale (one dot per article); single articles below.
Right: the selected story - the most sceptical and the most optimistic article side by side, then every article with tone and fact density.

Click a row = select, click a dot = mark that article, click an article or card = open it in the browser and mark it read, right click = bookmark,
wheel scrolls the pane under the cursor, Up/Down/PageUp/PageDown/Home/End move the selection, Enter opens the marked article,
**S** = sort, **H** = reading-habit drawer, **F5** = refresh, Esc = close the drawer. The hamburger menu (top left) opens
**Settings**, About, Debug and Quit.

Settings is a native GTK window with three tabs: **Feeds** (enable, rename, remove; *Add* checks the address over the network first),
**KI** (provider, API token, model list via *Test connection*; with a model set the first stories get a short AI headline) and
**FeedDaemon** (local daemon, or an external one with address, token, optional *Ignore certificate errors*, *Test connection*).
Changes apply with **OK**.

## Layout
- `../common/src/app.nim` state, input, drawing (through `gfx`; `ui/panels.nim`, `ui/storyview.nim`, `ui/dialogs.nim` are included into it);
  `worker.nim` ingest thread; `store.nim` SQLite; `scoring.nim`, `lexicon.nim`, `cluster.nim`, `contrast.nim`, `habits.nim`
- `src/gfx.nim` Cairo/Pango primitives · `src/platform.nim` data dir, UI-thread messages, timers, URLs, worker wake-up ·
  `src/echochamber.nim` GTK window and input controllers · `src/settingsdlg.nim` settings window
