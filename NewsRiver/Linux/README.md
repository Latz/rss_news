# NewsRiver (Linux)

Horizontal multi-column RSS/Atom stream (Nim, GTK 4, Cairo/Pango). The application logic (columns, clustering, query
filter, input handling, drawing code, storage) is shared with the Windows version in `../common`; this directory holds
only the GTK window, the Cairo/Pango drawing backend and the platform glue (`src/gfx.nim`, `src/platform.nim`).

Build: `nimble build_release` (or `nim c -o:build/newsriver src/newsriver.nim`). Tests: `nimble test`. Install: `nimble install_user`.
Build requirements (pkg-config): `libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev`; at run time also `libsqlite3.so.0`.

- Data: `$XDG_DATA_HOME/newsriver` (`~/.local/share/newsriver`; override with `NEWSRIVER_DATA=<dir>`): `newsriver.db` (articles, read/bookmark flags),
  `config.json` (feeds, columns). `--nofetch` starts offline; `NEWSRIVER_TRACE=1` writes startup stage timings to `/tmp/newsriver-trace.txt`.
- Fetching goes through the feeddaemon when it runs, otherwise through feedcore (`feedDaemon` = `never` in `config.json` keeps it off the daemon).
- The window follows the desktop's light/dark scheme (polled every 2 s). Wayland and X11 alike; no X11-specific code.

## Use
| | |
|---|---|
| Click story | select + mark read; columns linked to it (header `↳`) refill with related coverage |
| Double-click / Ctrl+click / Enter | open in the default browser |
| Drag header | reorder columns (animated) |
| Drag story onto a column | Topic column: widens its query with the story's key term; any other: Read Later |
| Drag right edge | resize column (280-480 px) |
| Wheel / Shift+Wheel / ← → Home End | scroll column / canvas |
| `✎` | edit a column's filter · `↳` cycle link parent · `✕` close |
| `+ Feed` `+ Topic` `+ Clusters` `F5` | add / refresh (Ctrl+V pastes into the input box) |

Topic query: `open source linux | -kernel | "exact phrase"` - space = AND, `|` = OR, `-` = NOT, words match as prefixes.

## Layout
- `../common/src/app.nim` state, layout, input, drawing (through `gfx`); `engine.nim` clustering/query/column lists;
  `feeds.nim` feedcore mapping; `fetchpool.nim` fetch workers; `store.nim` SQLite (library loaded at run time) + JSON config
- `src/gfx.nim` Cairo/Pango primitives · `src/platform.nim` data dir, UI-thread messages, timers, URLs · `src/newsriver.nim` GTK window and input controllers
