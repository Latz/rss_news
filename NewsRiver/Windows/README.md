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
- `d2d.nim` hand-written COM vtable bindings (winim has none for D2D/DWrite)
- `engine.nim` clustering (token overlap + union-find), importance score, query filter, column lists
- `feeds.nim` tolerant RSS/Atom/RDF scanner · `net.nim` WinHTTP worker pool · `store.nim` SQLite + JSON
- `newsriver.nim` window, render loop, input
