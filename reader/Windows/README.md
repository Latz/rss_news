# reader

Dense, keyboard-first RSS reader for Windows in the look and with the keys of SignalGrid (Win32 + Direct2D/DirectWrite,
monospace rows, vim keys, `:` command line), on the `reader` store (SQLite with FTS5, folders, OPML) and with
reader2's full text in the reading pane.

```
nimble release        # reader.exe
nimble test           # ../common/tests and tests
reader.exe --import-opml feeds.opml
```

Code: `src/reader.nim` (window procedure, start-up) and the Windows modules `src/reader/win.nim` (Win32 helpers),
`feedmenu.nim`, `logwin.nim`. The program itself is platform-neutral and shared with `../Wayland`:
`../common/src/reader/app.nim` (state, drawing, keys, commands), `cmdline.nim` (counts, `gg`, command parsing; tested)
and the rest of that folder; they import `win`, `gfx`, `feedmenu`, `logwin` and `reader2/...` by name, `src/reader.nim.cfg`
puts the Windows ones on the path. Reused by import: SignalGrid's `gfx.nim` (Direct2D), reader2's `textloader`,
`imageloader`, `daemonfeed`, `settings`, `settingsdlg` and `fulltext` / `grid`.

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, unread, feeds ok/total, failing feeds; right: fetch progress or the feed daemon state |
| SOURCES | ALL, ★ STARRED, » READ LATER, folders (always open) and feeds; health dot (red = last fetch failed), unread count, 24 h sparkline |
| STORIES | unread dot, star, age (heat-coloured), source, headline; read stories dimmed; click a column title to sort |
| READ | headline, SRC / BY / TIME / LINK / READ, then the text wrapped to the pane; `p` hides the pane |
| Bottom | mode chip (NORMAL / SEARCH / COMMAND), search or command line, messages, a pending count |

Two modes, switched with `F11`, `:mouse [on|off]` or a click on the mode chip (kept in `settings.json` as `mouseMode`):
keyboard mode (above; the mouse works too) and mouse mode, which adds a button bar under the top strip for the whole
program (Refresh, Search, the switch Unread only, lit while on, Undo, Settings, Help; right: Keyboard
mode) and, above the status line, each pane's own buttons right under it: SOURCES (Add, Delete, Mark read), STORIES
(Prev, Next, ◀ / ▶ Unread, Read (lit when read), Star, Later), READ (Open in browser, Copy link). A pane that is not
shown hands its buttons to STORIES. Each button does what its key does; Delete asks in a Yes/No box.

A story picked with the keys or the mouse counts as read once READ shows it; the story selected automatically (start,
other source) does not.

## Star and read later

Both keep a story (old read stories are deleted, starred and read-later ones never), but they mean different things:

| | ★ Star (`s`, view `S`) | » Read later (`x`, view `X`) |
|---|---|---|
| Meaning | worth keeping: a bookmark, an archive | not now, but soon: a reading list |
| Ends | only when you take the star off again | by itself once you read the story: shown in READ while the READ LATER view is open, or opened in the browser (`Enter` / `o`) from any view |
| Order of the view | newest first, like every feed | in the order you put them on the list (oldest first) |
| Read state | independent: a starred story can be read or unread | the story leaves the list when read; just scrolling past it does not count |

A story can carry both. Both are undoable with `Ctrl-z`.

## Keys

`j k` / arrows move, `gg G` first/last, `5j` `12G` counts, `Ctrl-d/u` half page, `h l` / `Tab` switch pane
(SOURCES, STORIES, READ), `J K` next/previous source, `n N` next/previous unread, `Enter` / `o` open in the browser
(marks read), `m` / `Space` toggle read, `s` star, `S` starred view, `x` read later, `X` read-later view, `u` unread only,
`a f t` sort by age / source / title (again = reverse), `w` back to time order, `y` copy link, `p` READ pane on/off,
`r` refresh, `+ -` / `Ctrl+wheel` font size, `/` full-text search (FTS5, live; Esc clears), `:` command, `?` help,
`,` settings window. With READ focused: `j k` line, `Space` / `b` page (`Space` at the end: next unread), `gg G` start / end. Dragging the mouse in READ marks text, `Ctrl-c` (READ focused) copies it.
Windows keys: `F5` refresh, `Ctrl-c` copy link, `Ctrl-0` default font size, `Alt-1 2 3` focus SOURCES / STORIES / READ,
`Backspace` back to the source shown before (again: forth), `F11` mouse mode; in SOURCES `Home End` first / last feed,
`F2` rename (`:ren`), `Del` delete (asks).

Commands: `:add <url> [folder]` (checked first; the folder is created when missing, default: the selected folder),
`:del` (the selected feed with its stories, or the selected folder; its feeds stay; asks first: `y` deletes, any other key keeps), `:folder <name>`,
`:import <file.opml>`, `:font [name] N`, `:fulltext on|off`, `:theme [name]` (colours: blue / violet / teal / grass / amber, each `-dark` or `-light`, after Radix Colors), `:read` (marks the view read; in READ LATER it also empties the list), `:refresh`, `:settings`, `:q`.

## Full text

The feed text shows at once. When the feed carries only a teaser (< 1200 characters) and `:fulltext` is on (default),
a background thread loads the article page for the selected story and the next two; the longer of feed and page text
is shown. Results are cached in the `fulltext` table. Pictures are shown per feed (off unless switched on: `i`, `:images on|off`, the feed's right-click menu, the Pictures button in mouse mode; `:images all on|off` for every feed at once, over the setting per feed, which comes back when it goes off): the feed's own picture of the story on top and those of the page text where they stand, at most as wide as the pane and 2/3 as high. They are loaded in the background and kept in `images` next to the database (150 MB, least recently used go first).

## Fetching

Refresh at start and every 15 minutes. Like the other programs reader uses the feeddaemon when it runs (app id
`reader`), or an external one; set in the settings window (tabs Feeds and FeedDaemon).

## Files

`%APPDATA%eadereader.db` (feeds, stories, full-text cache), `feedstate.json` (HTTP/backoff state per feed),
`feeds.db` (the local daemon's deliveries), and two files that are kept in step with the running program:

- `settings.json`: `font`, `fontSize`, `pageText`, `theme` (also `auto`: light / dark as Windows is set), `feedDaemon` (`auto` / `never` / `remote`), `daemonUrl`, `daemonToken`
  (DPAPI-encrypted), `daemonInsecure`, `imagesAll` (pictures for every feed), `blindSearch` (`off` / `fast` / `standard` / `full`: how many well-known feed paths
  `:add` tries on a site whose pages name no feed). Unknown keys survive. A `settings.txt` of an earlier version is taken over once.
- `feeds.json`: the subscriptions, `{"folders": [["News", "Tech"]], "feeds": [{"url": "...", "title": "...", "folder": ["News", "Tech"], "images": true}]}` (`images`: pictures in READ, missing = off).
  A feed may also be a plain address string.

A watcher (ReadDirectoryChangesW) sees edits of either file while reader runs and applies them after a short settling time; changes made
in reader (`:add`, `:del`, `:folder`, `:import`, the settings window, feeds the daemon knows) are written to the files at once.
A file that is not valid, or a `feeds.json` without any usable feed while feeds exist, is ignored (status line says so). A feed
that is missing from `feeds.json` is deleted with its stories, a folder that is missing goes too. The files are written to a
`.tmp` next to them and renamed; a broken `settings.json` is saved as `settings.json.bad` before reader replaces it.
