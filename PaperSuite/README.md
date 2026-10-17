# PaperSuite

Two programs for the same job (monitoring scientific papers from RSS feeds, scoring them, keeping a PDF vault), built for
two ways of working:

| | PaperRadar | PaperDesk |
|---|---|---|
| Input | keyboard (vim-like keys) | mouse |
| Look | dense Bloomberg-style grid, 40+ rows | sidebar (topics, subjects) + cards with gist |
| Data folder | `%APPDATA%\PaperRadar` (`paperradar.db`) | `%APPDATA%\PaperDesk` (`paperdesk.db`) |
| Feed daemon id | `paperradar` | `paperdesk` |
| Single-instance lock | `Local\PaperRadarSingleton` | `Local\PaperDeskSingleton` |

## What is shared, what is not

**Shared: source code only** (`common/src`: types, topics, scoring, gist, repository, ingest, vault, downloader, config, the
Direct2D wrappers, `host.nim` with the daemon/fetch/download orchestration, `cells.nim`, `windowing.nim`, `sample.nim`).
Each program tells the shared code who it is once at startup (`appinfo.nim`: data folder, database name, daemon id, user agent).

**Not shared:** database, watched topics, feed list, settings, daemon registration, running state. The programs never look at
each other, so they can run side by side. Side effects to know about:

* PaperDesk registers at the feed daemon as a second app (`paperdesk`), so both programs fetch the same feeds separately
  (the daemon downloads every URL only once).
* Both use the same PDF folder `Documents\PaperVault` (`vaultDir` in `config.json` separates them). A PDF that is already
  there is not downloaded again; a download writes `<file>.part<pid>` first, so two programs never clash on one file.

## Feeds

Both programs have a feed manager window. PaperDesk uses the feed editor all programs of the repository share (`common/Windows/glassui`, Dear ImGui on DirectX 11)
behind the *Feeds* chip; PaperRadar has its own keyboard window in the look of the grid (`f`). The change is written the list to the database, to `feeds.txt` and to the feed daemon and starts a fetch;
removing a feed keeps its papers. (`common/src/feedsettings.nim`, `ingest.applyFeedList`, `ingest.rewriteFeedsFile`.)

## OpenAlex searches as feeds

Any OpenAlex search is a feed: add `https://api.openalex.org/works?search=fuzzing` (or with `&filter=...`, see docs.openalex.org) in the feed
editor or in `feeds.txt`. It is a JSON API, not RSS, so the program fetches it itself (`common/src/openalex.nim`, `ingest.fetchOpenAlex`):
newest 50 results, abstract rebuilt from the inverted index, DOI as identity (an arXiv paper merges with the arXiv feeds), PDF link when
OpenAlex knows one. The feed daemon is not told about these feeds and cannot switch them off.

### OpenAlex API key (optional)

Without a key all requests from one network share a small free daily budget (about 100 requests). So each OpenAlex feed is asked at most
every 6 hours, and with many OpenAlex feeds the pause grows (no key: all feeds of a program together stay within 40 requests a day, e.g.
12 hours for 20 feeds); when the budget is used up the status line says "OpenAlex: daily limit reached" and the feed is retried later. A free key
gives your own, larger budget:

1. Create a free key at <https://openalex.org/settings/api> (OpenAlex sends a confirmation link to your e-mail address).
2. Put it in the `config.json` of each program, next to its other settings (the programs have separate files):

   - PaperRadar: `%APPDATA%\PaperRadar\config.json`
   - PaperDesk: `%APPDATA%\PaperDesk\config.json`

   ```json
   { "openAlexKey": "your-key-here" }
   ```

   (If the file already has settings, add the line to them. Other keys stay as they are.)
3. Restart the program. The key is sent as `api_key=...` with every OpenAlex request, also when a new address is checked in the feed
   editor. It is stored as plain text in `config.json` and never written anywhere else; do not share that file.

With a key the pause is always 6 hours (it keeps the load low), however many OpenAlex feeds there are.

## Theme

Both programs have a dark and a light look. Default `auto` follows the Windows app colour setting (and switches while running when Windows does);
the user can force `light` or `dark`. Switch: `t` in PaperRadar, the row *Darstellung* at the bottom of the sidebar in PaperDesk (auto -> light -> dark).
The choice is saved as `"theme"` in `config.json`; the title bar follows (`common/src/gfx/theme.nim`).

## Layout

    common/                 shared Nim source, tests (nimble test), nim.cfg
    PaperRadar/Windows/     keyboard program (README there)
    PaperDesk/Windows/      mouse program (README there)
    sites.md                research on feed sources (valid for both)
    PLAN-PaperSuite.md      the plan this was built from

## Build and test

    cd common            && nimble test
    cd PaperRadar/Windows && nimble test && nim c -d:release -o:paperradar.exe src/paperradar.nim
    cd PaperDesk/Windows  && nimble test && nim c -d:release -o:paperdesk.exe  src/paperdesk.nim

Both programs have `--selftest` (and `--shot FILE`) that drive the real window on a sample database.
