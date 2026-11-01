# reader2

Dense, keyboard-first RSS reader for Windows in the style of SignalGrid, on glassui (Nim, Win32 + Dear ImGui) and the
`reader` store (SQLite with FTS5, folders, OPML). New compared with `reader`: one row per story, the full article text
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
| SOURCES | folders (always open) and feeds, red dot = last fetch failed, unread count; right click: add a feed (checked first) or a folder — into the clicked folder, next to the clicked feed, or at the top level on `ALL` |
| STORIES | age (coloured: < 1 h orange, < 6 h yellow, < 24 h blue), source (not when one feed is selected), headline (wrapped to the column width, the row grows with it); read stories dimmed |
| READ | headline (a click opens the article page in the default browser, like `o`), source · author · time · reading time · host, then the text |
| GRID (`g`) | instead of STORIES + READ: feeds × the last 48 hours, cell brightness = stories (log scale). A click on a cell lists that feed's stories of that hour |

The window can be resized at its edges and corners (at least 900 × 500), and the column borders (SOURCES | STORIES | READ)
can be dragged with the mouse; window size and column widths are saved in `layout.txt` when the window closes.

The reading pane shows the feed text at once. Meanwhile one background thread loads the article page and extracts the
main text (`common/src/fulltext.nim`: `<article>`, else `<main>`, else `<body>`; navigation, header, footer, asides,
forms and scripts dropped, link lists dropped); the selected story and the next two are loaded. The longer of feed text
and page text is shown. Results are cached in the `fulltext` table (`""` = nothing readable, not fetched again; network
errors are retried at the next selection). JavaScript-only pages give no text, `o` opens them in the browser.

## Layouts

| Layout | Columns |
|---|---|
| Drei Spalten (default) | SOURCES, STORIES, READ |
| Titelliste | SOURCES and a wide title list; a click or `Enter` opens the story in place of the list, `Backspace` or the button returns, `j k` step through the stories while reading |
| Magazin | SOURCES, cards (thumbnail = the story's first article picture, age, source, title, start of the feed text), READ; pages and thumbnails are loaded only for the cards in view, thumbnails at 320 px |

Font and size apply to the whole main window (sources, lists, headline, strip; rows and columns grow with the size);
the article text is laid out line by line in the chosen font (installed ones of Segoe UI, Georgia, Cambria, Calibri, Verdana,
Constantia, Times New Roman, Consolas), size (12–28 px) and line spacing (100–220 %).

## Keys

`j k` story, `J K` previous/next feed or folder, `Space b` page down/up in the text, `o` open in browser, `m` read/unread,
`s` star, `u` unread only, `r` refresh, `/` search (full text, FTS5), `g` list/grid, `Esc` closes the window (glassui).
Feeds are refreshed at start and every 15 minutes.

## FeedDaemon

Like the other programs, reader2 uses the feeddaemon when it runs (app id `reader2`): the daemon fetches, reader2 reads
its `feeds.db` and stores the stories with the same keys as its own fetch, so switching ways never duplicates a story.
Without a daemon reader2 fetches on its own. Feeds only the daemon holds are added at the top level; `r` asks the daemon
to refresh. An external daemon (over HTTP, with a token from `feeddaemon token create reader2`) delivers the articles
directly, without a local `feeds.db`.

## Settings

`,` or the `Settings` button opens the settings window, one tab per topic:

| Tab | Content |
|---|---|
| Feeds | the feed list (add by address, rename, delete); deleted or switched-off feeds are removed with their stories on OK |
| FeedDaemon | fetch itself / local FeedDaemon when it runs (default) / external FeedDaemon (address, token, ignore certificate errors, test connection) |
| Darstellung | Volltext von der Webseite laden, wenn der Feed keinen enthält (default on): the page is loaded for the text only when the feed text is a teaser (< 1200 characters), then the longer of both is shown; off = feed text only. Bilder anzeigen (default on, loads the page for its pictures in any case): the pictures of the article itself (`<article>`, else `<main>`, without author box, ads, sharing, related stories, asides) where they stand in the article text (pictures outside the text block, e.g. the lead image in the header, and all pictures when the feed text is shown: above the text), at most 6, copies in other sizes once; Layout: Drei Spalten / Titelliste / Magazin (see Layouts); Schrift, Größe and Zeilenabstand of the article text, with a live preview |

## Files

`%APPDATA%\reader2\reader2.db` (feeds, stories, full-text cache) and `feedstate.json` (HTTP/backoff state per feed), `layout.txt` (window size and column widths),
`settings.txt` (`key=value`: `feedDaemon=auto|never|remote`, `daemonUrl`, `daemonToken` DPAPI-encrypted, `daemonInsecure`, `showImages=1|0`, `pageText=1|0`, `layout=columns|titles|magazine`, `readingFont`, `readingSize`, `lineSpacing` in percent).
