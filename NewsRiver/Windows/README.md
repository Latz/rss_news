# NewsRiver

Horizontal multi-column RSS/Atom stream for Windows. One ~580 KB exe, Nim + Win32 + Direct2D/DirectWrite.

    nimble install winim
    nim c src/newsriver.nim        # -> bin/newsriver.exe  (config.nims sets release/orc/threads)

Data lives in `%APPDATA%\NewsRiver` (`newsriver.db` via the OS's `winsqlite3.dll`, `config.json`).
Override with `NEWSRIVER_DATA=<dir>`; `--nofetch` starts offline; `NEWSRIVER_TRACE=1` writes startup stage
timings to `%TEMP%\newsriver-trace.txt`.

## Use
| | |
|---|---|
| Click story | select + mark read; columns linked to it (header `↳`) refill with related coverage |
| Double-click / Ctrl+click / Enter | open in browser |
| Drag header | reorder columns (animated) |
| Drag story onto a column | Topic column: widens its query with the story's key term; any other: Read Later |
| Drag right edge | resize column (280-480 px) |
| Wheel / Shift+Wheel / ← → Home End | scroll column / canvas |
| `✎` | edit a column's filter · `↳` cycle link parent · `✕` close |
| `+ Feed` `+ Topic` `+ Clusters` `F5` | add / refresh |

Topic query: `open source linux | -kernel | "exact phrase"` - space = AND, `|` = OR, `-` = NOT, words match as prefixes.

## Layout
The platform-neutral application is shared with the Linux version (`../common/src`); this directory holds the Win32 window and the Direct2D backend.
- `../common/src`: `app.nim` state, layout, input, drawing (through `gfx`) · `engine.nim` clustering, importance score, query filter, column lists ·
  `feeds.nim` feedcore mapping · `fetchpool.nim` fetch workers · `store.nim` SQLite (winsqlite3.dll) + JSON
- `d2d.nim` hand-written COM vtable bindings (winim has none for D2D/DWrite) · `gfx.nim` the drawing primitives `app.nim` calls
- `platform.nim` data dir, UI-thread messages, timers, URLs · `newsriver.nim` window, message loop, DPI/Mica
