# Papercut

The anti-scroll RSS reader for Windows. Twice a day (07:00 and 18:00 by default) Papercut prints a
finished, paginated, multi-column newspaper edition from your feeds. When you reach the last page you
get *"Sie sind für heute vollständig informiert."* There is nothing more to scroll.

Single native exe (~580 KB), written in Nim. Direct2D + DirectWrite for typesetting, WinHTTP for
fetching. No browser engine and no runtime dependencies beyond the Windows system DLLs.

## Build
    nimble install winim
    windres papercut.rc -O coff -o papercut.res      # per-monitor-v2 DPI manifest
    nim c -d:release -o:papercut.exe src/papercut.nim

## Use
| Key | Action |
|---|---|
| Space, PageDown, Right, mouse wheel, click | next page |
| Left, PageUp, Backspace | previous page |
| Home / End | cover / completion screen |
| P | request a special edition (throttled, default 120 min) |
| N, Enter, click the banner | open a newly printed edition |
| Ctrl+Left / Ctrl+Right, `[` / `]` | older / newer edition |
| D | night mode (remembered) |
| click a headline or image | open the article in your browser |
| Esc | quit |

Command line: `--generate` builds whatever edition is due and exits (no window); `--install-task`
registers two Windows scheduled tasks that run it 15 minutes before each edition, so editions exist
even when the reader is closed. `--demo` shows a built-in sample edition without any network.

## Data and settings
`%APPDATA%\Papercut\` (override with the `PAPERCUT_HOME` environment variable):
`settings.json` (edition times, lead time, feeds, article count, throttle, `renderer`),
`state.json`, `papercut.log`, and one folder per edition under `editions\` (`edition.json`, cached
images, a `layout.bin` typeset cache). Editions are read fully offline.

## Layout of the code
`src/d2d.nim` hand-written COM bindings (winim has none for D2D/DWrite) · `layout.nim` the
typesetter · `render.nim` Direct2D drawing · `feed.nim` WinHTTP + RSS/Atom + readability ·
`editor.nim` dedupe/score/roles · `press.nim` edition pipeline · `scheduler.nim` edition calendar ·
`store.nim` persistence · `hyphen.nim`, `typo.nim` text polish.

Tests: `nim c -r --app:console -p:src tests/test_units.nim` (pure logic) and
`tests/gen.nim` (live pipeline against the real feeds).
