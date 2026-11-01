# reader2

Dense, keyboard-first RSS reader for Windows in the style of SignalGrid, on glassui (Nim, Win32 + Dear ImGui) and the
`reader` store (SQLite with FTS5, folders, OPML). New compared with `reader`: one line per story, the full article text
in the reading pane, and a time grid.

```
nimble release        # reader2.exe
nimble test           # ../common/tests
reader2.exe --import-opml feeds.opml
```

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, unread, feeds, failing feeds, `[ALL]/[UNREAD]`, `[LIST]/[GRID]`, search, status |
| SOURCES | folders (always open) and feeds, red dot = last fetch failed, unread count |
| STORIES | age (coloured: < 1 h orange, < 6 h yellow, < 24 h blue), source (not when one feed is selected), headline; read stories dimmed |
| READ | headline, source · author · time · reading time · host, then the text |
| GRID (`g`) | instead of STORIES + READ: feeds × the last 48 hours, cell brightness = stories (log scale). A click on a cell lists that feed's stories of that hour |

The window can be resized at its edges and corners (at least 900 × 500), and the column borders (SOURCES | STORIES | READ)
can be dragged with the mouse; window size and column widths are saved in `layout.txt` when the window closes.

The reading pane shows the feed text at once. Meanwhile one background thread loads the article page and extracts the
main text (`common/src/fulltext.nim`: `<article>`, else `<main>`, else `<body>`; navigation, header, footer, asides,
forms and scripts dropped, link lists dropped); the selected story and the next two are loaded. The longer of feed text
and page text is shown. Results are cached in the `fulltext` table (`""` = nothing readable, not fetched again; network
errors are retried at the next selection). JavaScript-only pages give no text, `o` opens them in the browser.

## Keys

`j k` story, `J K` previous/next feed or folder, `Space b` page down/up in the text, `o` open in browser, `m` read/unread,
`s` star, `u` unread only, `r` refresh, `/` search (full text, FTS5), `g` list/grid, `Esc` closes the window (glassui).
Feeds are refreshed at start and every 15 minutes.

## FeedDaemon

Like the other programs, reader2 uses the feeddaemon when it runs (app id `reader2`): the daemon fetches, reader2 reads
its `feeds.db` and stores the stories with the same keys as its own fetch, so switching ways never duplicates a story.
Without a daemon reader2 fetches on its own. Feeds only the daemon holds are added at the top level; `r` asks the daemon
to refresh. `feedDaemon=never` in `%APPDATA%\reader2\settings.txt` turns the daemon off.

## Files

`%APPDATA%\reader2\reader2.db` (feeds, stories, full-text cache) and `feedstate.json` (HTTP/backoff state per feed), `layout.txt` (window size and column widths).
