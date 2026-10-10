# SignalGrid

Keyboard-first, ultra-dense RSS/Atom terminal for Windows. Nim + Win32 + Direct2D/DirectWrite, no GUI dependencies.

```
nimble build      # or: nim c -d:release --app:gui -d:strip --opt:size src/signalgrid.nim
build\signalgrid.exe
```

Needs Nim >= 2.0 and `winim` (`nimble install winim`). Output is a ~330 KB exe.

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, story/unread/feed-health totals |
| Left: SOURCES | categories and feeds, health dot, unread count, 24 h sparkline per feed |
| Center: STORIES | age (heat-coloured), source, `×N` cross-source coverage, headline. Watch-list hits are orange |
| Right: INTEL | selected story detail, summary, other sources covering the same topic, feed activity |
| Bottom | mode chip, search / command line, status messages |

## Keys

`j k` / arrows move, `gg G` first/last, `5j` `12G` counts, `Ctrl-d/u` half page, `h l`/`Tab` switch pane,
`Enter`/`o` open (marks read), `m`/`Space` toggle read, `M` mark view read, `s` star, `S` starred view,
`u` unread only, `n N` next/prev unread, `w` sort by coverage, `y` copy link, `p` toggle intel,
`r` refresh all, `R` refresh scope, `+ -` / `Ctrl+wheel` font size, `/` live filter, `:` command, `?` help.

Commands: `:add <url> [CAT] [name]`, `:del`, `:watch kw...`, `:sort hot|time`, `:font [name] N`,
`:interval S`, `:read`, `:refresh`, `:daemon ...`, `:q`.

## Feeddaemon

By default SignalGrid uses the local Windows feeddaemon when it runs and otherwise fetches itself. To use the external
(Linux) feeddaemon over HTTP(S) instead, create a token there (`feeddaemon token create signalgrid`) and either add
`@feeddaemon remote https://host:8765 <token> [insecure]` to `feeds.txt` or type `:daemon remote <url> <token> [insecure]`
(`insecure` accepts a self-signed certificate). `:daemon test` checks the connection, `:daemon local` / `:daemon never`
switch back; changes apply after a restart. The status line then reads "External feed daemon active"; if the server or the
token fails, SignalGrid falls back to its own fetching. The token is stored in plain text in `feeds.txt`.

## Files

`%APPDATA%\SignalGrid\feeds.txt` (feed list, `@watch`, `@interval`, `@font`) and `cache.tsv` (stories + read/star state).

## Flags

`--offline` (no network), `--timing` (writes startup/frame timings to `timing.txt`), `--synth N` (N fake stories, never persisted),
`--gpu` (hardware Direct2D target instead of the default software rasteriser).

## Measured (this machine, Win10, release build)

| Target | Result |
|---|---|
| < 16 ms per keypress | median 10 ms/frame with 5,000 stories (430 frames) |
| Zero idle CPU | 0.00 s over 10 s idle (one 30 s housekeeping timer) |
| < 25 MB with 5,000 stories | 25.3 MB private working set; about 16 MB with a real 370-story load after trim |
| < 80 ms cold start | not met: first frame at ~180-270 ms. A bare empty Win32 window costs ~100 ms to show here |

Notes: rendering uses a Direct2D HWND target (software rasteriser by default: lower RAM and faster startup than the GPU path here).
DirectComposition / Acrylic / Mica are not implemented: they need a D3D11 swap chain, which costs the memory and startup budget above.
The window gets a dark title bar (and a matching caption colour on Windows 11).

`tests/fetch_all.nim` fetches and parses every default feed live.
