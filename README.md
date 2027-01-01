# rss_news

Three programs that show RSS/Atom feeds, and the libraries they share.

| Directory | What |
|---|---|
| `MidashiGawa/Windows` | floating headline ticker for Windows (Nim, Win32 + Direct2D) |
| `MidashiGawa/Wayland` | the same ticker for KDE Plasma on Wayland (Nim + Qt6) |
| `newsboard/Windows` | calm news board with optional AI ranking (Nim, Win32 + Direct2D + Dear ImGui) |
| `common/feedcore` | feed loading shared by all three: fetch, decode, parse, schedule, JSON/state helpers |
| `MidashiGawa/common` | what only the two MidashiGawa programs share: model, ticker layout, seen history, age settings |
| `common/Windows/gpu` | `wingpu`: Direct2D / DirectWrite / DirectComposition bindings (MidashiGawa + Newsboard) |
| `common/Windows/winhttp` | WinHTTP client, the Windows transport backend of `feedcore/http` |
| `common/Windows/winsys` | small Windows helpers (dark mode, window classes, topmost, ...) |

The packages find each other through `--path` entries in the `.nim.cfg` files, so build from a checkout of this
repository. Every package has its own `.nimble` with a `test` task (`nimble test`); the GUI tests need a Windows
desktop session. See the README of each library for details.

## Manuals

The user manuals are in the [wiki](https://github.com/Latz/rss_news/wiki). It is a copy: edit the manuals here,
get them into `main`, then run `python tools/wiki_sync.py`.

## History

This repository was formed from two earlier ones. The first commit joins their histories:
`MidashiGawa/` is the former MidashiGawa repository (branch `ai`), `newsboard/Windows/` the former Newsboard
repository (branch `main`; its 23 newest commits were never pushed to GitHub, and no remote is configured here).
The old branches stay reachable under `refs/archive/`:

    git log refs/archive/midashigawa/advanced    # theme presets, comments (not merged; paths without the MidashiGawa/ prefix)
    git log refs/archive/midashigawa/master
    git log refs/archive/newsboard/origin-main

A plain `git clone` does not copy `refs/archive/`; fetch them with
`git fetch <remote> "refs/archive/*:refs/archive/*"`.
