# EchoChamber - story comparison

Native Windows RSS/Atom viewer (Nim, Win32 + Direct2D/DirectWrite) that shows how differently publishers cover the same story.
Articles about the same event (>= 2 publishers) form a **story**. Every article has a **tone** (sceptical/alarmist -1 .. optimistic/constructive +1)
and a **fact density** (opinion 0 .. data 1), both scored offline from title and teaser.

## Build / test
    nim c -d:release -d:danger --opt:speed --cc:gcc --app:gui --passL:-static --passL:-s -o:echochamber.exe src/echochamber.nim
    nim r --app:console ../common/tests/test_scoring.nim      (also the other ../common/tests/test_*.nim; tests/test_worker_modes.nim here)
`build-release.bat` / `build-dev.bat` hold the same commands (run them from a drive-letter cwd, not a UNC path).
Parser and fetcher are the shared `../../common/feedcore` (as in MidashiGawa/Newsboard); SQLite is the vendored
amalgamation compiled into the exe (`-d:staticSqlite` in `nim.cfg`; source `common/vendor/sqlite/sqlite3.c`, shared with DevFeed; no DLL). The binding is the shared `common/sqlite`.

## Use
Two panes. **Left:** one row per story, most divided coverage first, with a sceptical..optimistic scale (one dot per article, the bar behind the dots
spans the tone range) and a tag *divided / mixed / consistent*. Below the stories come single articles that no other publisher covers yet.
**Right:** the selected story - the most sceptical and the most optimistic article side by side, the tone words and the wording unique to each half,
then every article of the story with tone and fact density.

Click a row = select, click a dot = mark that article, click an article or card = open it in the browser and mark it read, right click = bookmark,
mouse wheel scrolls the pane under the cursor, Up/Down/PageUp/PageDown/Home/End move the selection, Enter opens the marked article,
**S** = sort (most divided / newest / most sources / unread first), **H** = reading-habit drawer, F5 = refresh, Esc = close the drawer.
**Hamburger menu** (top left): Settings, About, Quit. Settings opens a window with three tabs. **Feeds** (ported from newsboard): the feed list with enabled checkbox, name, address and delete per row, and an address field + *Add* that checks the feed over the network (reachable, valid RSS/Atom, takes the feed's own title) before it is inserted; OK needs at least one valid feed, writes `feeds.json` and the running fetcher picks the new list up at once (`feedlist.nim`, `feedcheck.nim`). **FeedDaemon** (ported from newsboard): a local daemon is looked for (*Search again*) and can be used, or an external one is reached over HTTP (address, bearer token from `feeddaemon token create echochamber`, optional *Ignore certificate errors*, *Test connection*). With an external daemon the articles arrive over HTTP, are scored here and stored in `matrix.db`; OK saves `feedDaemon` (`auto` / `never` / `remote`), `daemonUrl`, `daemonToken`, `daemonInsecure` in `settings.json` and restarts the link at once (`daemonlink.nim`, worker command `ckApplyDaemon`). **KI**: AI provider (off / Anthropic / OpenAI / Mistral / Ollama),
API token field (Ctrl+V pastes; the token is stored in plain text in `settings.json` under `"ai"`, an empty field falls back to `ANTHROPIC_API_KEY` /
`OPENAI_API_KEY` / `MISTRAL_API_KEY`), a model dropdown and **Test connection**: it fetches the provider's model list (`aiclient.nim`, WinHTTP on a helper thread),
sorts it alphabetically and fills the dropdown. The chosen model is stored per provider; nothing calls an AI for scoring yet.
**Story titles:** with a provider, model and token set, the first 40 stories of the list (at most 15 per run, each story once) get a short neutral headline written by the AI
instead of the keyword name (`aiclient.nim`: one chat request per story with up to 8 of its headlines, `aititles.nim` keeps them in `titles.json`). A failed run (bad token, no connection)
shows its reason under the usage line and stops until OK is pressed in the settings again. Extra tests: `tests/test_aiclient.nim`, `tests/test_usage.nim`.
The header (top right) shows the active provider, model and the tokens used so far (in / out), kept in `usage.json` (`usage.nim`: `addUsage` is what an AI call reports to).
Changes only take effect with **OK** (or Enter); **Cancel**, Esc or a click on the backdrop discards them.
Data in `%APPDATA%\echochamber\` (`feeds.json`, `settings.json`, `matrix.db`).
`ECHOCHAMBER_DATA=<dir>` uses another data directory (second profile, tests).
The first read of an article is stored in `reading_log` (an addition to the spec schema; it survives pruning).
Set `ECHO_TRACE=1` to append startup stage timings to `%TEMP%\echochamber_trace.txt`.

## Layout
The platform-neutral code (everything but the Win32 window, Direct2D and the SQLite binding) lives in `../common/src`, shared with the Linux version in `../Linux`; this directory holds `src/echochamber.nim` (window), `gfx.nim` (Direct2D adapter), `platform.nim`, `glass.nim`, `d2d.nim`.
The drawing code in `common/src/app.nim` (with `ui/panels.nim`, `ui/storyview.nim`, `ui/dialogs.nim`) draws through `gfx`.
`scoring.nim` + `lexicon.nim` (DE/EN heuristics), `store.nim` (schema from the spec; SQLite binding: `common/sqlite`),
`cluster.nim` (offline story clustering: IDF-cosine over title+teaser keywords, >= 2 publishers, persisted in
`topic_clusters`/`article_clusters`), `contrast.nim` (most sceptical vs. most optimistic article of a story, tone words, wording unique to each half),
`habits.nim` (reading log -> filter-bubble index, tone/publisher mix vs. offer, suggestions), `ui/storyview.nim` (the two panes: story list and comparison)
and `ui/panels.nim` (click targets, drawing helpers, reading-habit drawer), `ui/dialogs.nim` (menu, settings, about, debug), all included into `app.nim`, `worker.nim` (ingest thread: feedcore fetch -> score -> SQLite -> `ueNewData`),
`d2d.nim` (hand-written COM vtables; winim has no Direct2D).

## Feed daemon (optional)
With the feeddaemon running (`feeddaemon/Windows`), EchoChamber lets it fetch, score and write into `matrix.db`
(`app_id` `echochamber`) and only reads and clusters; `worker.nim` keeps the feedcore cycle as the builtin way. The status line
names the active way (`Feed daemon active · ...` / `Built-in fetching (...)`). `settings.json`: `"feedDaemon": "never"` turns the search off.
Details: `common/Windows/feeddaemonclient/README.md`. Extra test: `tests/test_worker_modes.nim` (builtin, daemon, fallback).
