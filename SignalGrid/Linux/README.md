# SignalGrid for Linux

The Linux version of SignalGrid: one GTK 4 window with a single drawing area, drawn with Cairo/Pango on the same monospace cell
grid as the Windows version (Direct2D). It runs on GNOME, XFCE and KDE Plasma, on Wayland and X11 (the toolkit picks the display
server; no X11-only calls). What the program does, its keys, commands and `feeds.txt` directives are described in
`../Windows/README.md` and are identical here.

## Layout

| Directory | Contents |
|---|---|
| `../common/src` | platform-neutral code: `app.nim` (state, commands, keys, all drawing), `types`, `feedparse`, `analytics`, `ai`, `daemonfeed`, `color`, `uitypes`; `../common/feeds.txt` default feed list |
| `src` | Linux part: `signalgrid.nim` (GTK window), `gfx.nim` (Cairo/Pango), `platform.nim` (timers, clipboard, URL, config dir), `http.nim` (std/httpclient), `gtkextra.nim` |
| `../../common/Linux` | shared with the other programs: `gtk4` bindings, `stdhttp` backend, `feeddaemonclient` (Unix socket) |

`app.nim` imports the modules `gfx`, `http` and `platform` by name; each platform directory provides them (`src/signalgrid.nim.cfg`
puts `src` on the path).

## Build

    sudo apt install libgtk-4-dev libcairo2-dev libpango1.0-dev libssl-dev     # Debian / Ubuntu
    nimble build_release    # -> build/signalgrid   (Nim >= 2.0; regex, zippy, brotli come from nimble)
    nimble test             # offline tests of the AI logic
    nimble install_user     # ~/.local/bin/signalgrid + .desktop file + icon

Quick start without network: `build/signalgrid --synth 3000` fills the window with fake stories. Flags: `--offline`, `--min-ai N`, `--timing`.

## Data

`$XDG_CONFIG_HOME/signalgrid` (default `~/.config/signalgrid`): `feeds.txt` (feed list and `@...` directives), `.cache.tsv`,
`.ai-usage.txt`, `.daemon-feeds.txt`. On first start `feeds.txt` is copied from the default list `../common/feeds.txt` (found relative
to the executable in `build/`).
The font is the `@font <name> <size>` directive; the default is the system `Monospace`, with JetBrains Mono / Cascadia Mono /
DejaVu Sans Mono / Liberation Mono as fallbacks when the named family is missing.

## Feeddaemon

With the Linux feeddaemon running (app id `signalgrid`) the articles come over its Unix socket; without it SignalGrid fetches itself.
`@feeddaemon remote <url> <token>` uses an external daemon over HTTP.
