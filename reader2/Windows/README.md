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
| READ | headline (a click opens the article page in the default browser, like `o`), source · author · time · reading time · host, then the text; without article pictures the feed's own picture stands above the text |
| GRID (`g`) | instead of STORIES + READ: feeds × the last 48 hours, cell brightness = stories (log scale). A click on a cell lists that feed's stories of that hour |

The title bar has, left of the close button, a button that hides the window to the notification area (a left click on
the orange RSS icon brings it back, its right-click menu has Open and Quit) and maximize / restore (fills the work area of
the monitor, the taskbar stays visible). The window can be resized at its edges and corners (at least 900 × 500), and the column borders (SOURCES | STORIES | READ)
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
| Magazin | SOURCES, cards (thumbnail, age, source, title, start of the feed text), READ. Thumbnail = the feed's own picture of the story, in its smaller variant when the feed offers one (`story.thumb_url`: smallest width >= 320 or media:thumbnail, else `image_url`; no page load), else the article's first picture when its page was loaded already, else the page's share image (og:image): only the first 96 KB of the page are loaded, for the cards in view, and the result is kept in the `share_image` table. Pages load on 3 threads, the selected story first; cards scrolled away leave the queue. Known thumbnails are also loaded one screen above and below; those further away leave the queue. Pictures load on 4 threads, the reading pane's first; the threads also decode them (320 px for thumbnails, 1000 px for the reading pane), the UI thread only uploads at most 6 per frame. Downloaded picture files are kept in `images\` (least recently used deleted beyond 150 MB) |

Font and size are set per column (Quellen = SOURCES, Titel = STORIES / magazine cards / grid, Artikel = READ); rows and
distances in a column grow with its size, the top strip and the key line keep Segoe UI 17 px. The article text is laid
out line by line in its font (installed ones of Segoe UI, Georgia, Cambria, Calibri, Verdana,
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
| Darstellung | Volltext von der Webseite laden, wenn der Feed keinen enthält (default on): the page is loaded for the text only when the feed text is a teaser (< 1200 characters), then the longer of both is shown; off = feed text only. Bilder anzeigen (default on, loads the page for its pictures in any case): the pictures of the article itself (`<article>`, else `<main>`, without author box, ads, sharing, related stories, asides) where they stand in the article text (pictures outside the text block, e.g. the lead image in the header, and all pictures when the feed text is shown: above the text), at most 6, copies in other sizes once; Layout: Drei Spalten / Titelliste / Magazin (see Layouts); Schrift and Größe per column (Quellen, Titel, Artikel), Zeilenabstand of the article text, with a live preview per column |

## Measuring

With the environment variable `READER2_TIMING` set, `timing.log` next to the database gets a line when all magazine cards
in view have their thumbnails (milliseconds from the first frame after the list was loaded), and one per share-image
request. Measured on 2026-11-02 with 8 cards in view: about 1 s with empty caches, 0.3–0.4 s on later starts.

## Files

`%APPDATA%\reader2\reader2.db` (feeds, stories, full-text cache) and `feedstate.json` (HTTP/backoff state per feed), `layout.txt` (window size, column widths, the selected feed or folder and the closed folders; written as soon as the
selection or a folder changes), `images\` (picture cache),
`settings.txt` (`key=value`: `feedDaemon=auto|never|remote`, `daemonUrl`, `daemonToken` DPAPI-encrypted, `daemonInsecure`, `showImages=1|0`, `pageText=1|0`, `layout=columns|titles|magazine`, `sourcesFont`, `sourcesSize`, `storiesFont`, `storiesSize`, `readingFont`, `readingSize`, `lineSpacing` in percent).
