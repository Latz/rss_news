# FeedMatrix

> FeedMatrix — a dense, keyboard-first RSS reader built for information junkies and terminal minimalists.

Dense, keyboard-first RSS reader for Windows in the look and with the keys of SignalGrid (Win32 + Direct2D/DirectWrite,
monospace rows, vim keys, `:` command line), on the `feedmatrix` store (SQLite with FTS5, folders, OPML) and with
reader2's full text in the reading pane.

```
nimble release        # feedmatrix.exe
nimble test           # ../common/tests and tests
feedmatrix.exe --import-opml feeds.opml
```

Code: `src/feedmatrix.nim` (window procedure, start-up) and the Windows modules `src/feedmatrix/win.nim` (Win32 helpers),
`feedmenu.nim`, `logwin.nim`. The program itself is platform-neutral and shared with `../Wayland`:
`../common/src/feedmatrix/app/app.nim` (entry points for the window procedure), `cmdline/cmdline.nim` (counts, `gg`, command parsing; tested)
and the other folders beside them, each with a module of its name that passes its parts on; they import `win`, `gfx`, `feedmenu`, `logwin` and `reader2/...` by name, `src/feedmatrix.nim.cfg`
puts the Windows ones on the path. Reused by import: SignalGrid's `gfx.nim` (Direct2D), reader2's `textloader`,
`imageloader`, `daemonfeed`, `settings`, `settingsdlg` and `fulltext` / `grid`.

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, unread, feeds ok/total, failing feeds; right: fetch progress or the feed daemon state |
| SOURCES | ALL, ★ STARRED, » READ LATER, ! ALERTS (only while there are unread stories that came with an alert, see `:alert`), / SEARCH (only while there are saved searches: those, newest stories first; they are run again after every refresh, the number is the unread stories they find), ⚠ ERRORS (only while feeds failed their last fetch: those feeds, also kept in their folders; `z` / `Z` or a click fold it), folders (`z` / `Z` close and open them) and feeds (those without a folder above all folders); health dot (red = last fetch failed), unread count, 24 h sparkline (Settings) |
| STORIES | unread dot, star, age (heat-coloured), source, headline; read stories dimmed; click a column title to sort. The list starts with 300 headlines and loads more when its end comes near, `+` behind the number (`12/300+`) = there are more; sorted by source or headline it only holds those loaded so far |
| READ | headline, SRC / BY / TIME / LINK / READ, then the text wrapped to the pane; `p` hides the pane |
| Bottom | mode chip (NORMAL / SEARCH / COMMAND), search or command line, messages, a pending count |

Two modes, switched with `F11`, `:mouse [on|off]` or a click on the mode chip (kept in `settings.json` as `mouseMode`):
keyboard mode (above; the mouse works too) and mouse mode, which adds a button bar under the top strip for the whole
program (Refresh, Search, the switch Unread only, lit while on, Undo, Settings, Help; right: Keyboard
mode) and, above the status line, each pane's own buttons right under it: SOURCES (Add, Delete, Mark read), STORIES
(Prev, Next, ◀ / ▶ Unread, Read (lit when read), Star, Later), READ (View, Open in browser, Copy link, Pictures). A pane
that is not shown hands its buttons to STORIES. Each button does what its key does; Delete asks in a Yes/No box.

A story picked with the keys or the mouse counts as read once READ shows it; the story selected automatically (start,
other source) does not, and READ stays empty while SOURCES has the focus. Headlines scrolled over the top edge of
STORIES (wheel, scrollbar) count as read too. Read stories stay in the unread-only list, and a feed marked read with `R`
stays in SOURCES, until another source is chosen.

Right-click on a feed (a list as for `:add`: `j`/`k`, Enter or click, Esc): Rename feed, Details (addresses, counts, stories per hour, Check, Find feed, Delete feed), Pictures on / off, Alert on / off (a system message with feed title and headline for new stories, see `:alert`), Delete feed (asks first; several feeds of the same name are listed to choose from). Links in the READ text are
numbered `[n]` (a bare http(s) address too) and open with a click or `<n>o`.

Feed ranking (Settings, `rankFeeds`): feeds used often (clicks, reading time on a headline) move up in their folder; the
order is taken at start and when the option is switched, so it does not jump while you read. Feeds moved up show their
name in the accent colour.

With `rankFeeds` on, the group ★ FEATURED lists the feeds used most, by use per story of the last 30 days. A feed only qualifies
with a rank of at least 2.0 (fixed); `:settings featured N` (default 10) is the upper limit, so the list can be shorter, and
`:settings featured 0` hides the group. The group ⚠ ERRORS (feeds whose last fetch failed) is hidden with `:settings errors off`.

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

A number before a key repeats it or picks a line (`5j`, `12G`, `3o`, `7R`). Small letter: the selection; capital: the bigger thing (`r` / `R`, `s` / `S`, `x` / `X`, `z` / `Z`).

| Key | Action |
|---|---|
| **Moving** (the same in every pane) | |
| `j` `k` / `↓` `↑` | next / previous line (headline, feed, or READ line when READ has the focus) |
| `gg` `G` / `Home` `End`, `<n>G` | first / last, line n. `G` loads up to about 10 000 headlines, pressed again it goes on |
| `Space` `Shift-Space` / `PgDn` `PgUp` | page down / up; `Space` at the end of the READ text: next unread story |
| `Ctrl-d` `Ctrl-u` | half a page down / up |
| `H` `M` `L` | top / middle / bottom headline on screen |
| `Ctrl-e` `Ctrl-y` | scroll the READ text from any pane |
| **Panes and sources** | |
| `h` `l` / `←` `→` / `Tab` `Shift-Tab` | pane to the left / right (SOURCES, STORIES, READ) |
| `Alt-1` `Alt-2` `Alt-3` | focus SOURCES / STORIES / READ |
| `J` `K` | next / previous source |
| `n` `N` | next / previous unread story |
| `Ctrl-o` / `Backspace`, `Ctrl-i` | back / forth through the sources you read in |
| `z` / `Z` | close / open the folder; all folders |
| **Read state** | |
| `r` | toggle read |
| `R`, `<n>R` | mark the selected feed, folder or ALL read; what is older than n days |
| `s` / `S` | star the story / starred view |
| `x` / `X` | read later / read-later view |
| `V` (STORIES focused), `5r` `5s` `5x` | read / star / read later for a range of headlines, one undo step |
| `Enter` / `o` | open the story in the browser (marks it read) |
| `<n>o` | open link `[n]` of the READ text; `<n>` alone (READ focused) shows its address first |
| `Ctrl-z` | the last 100 changes (read, star, read later, feeds, folders); the chosen one is undone alone |
| **View** | |
| `u` | unread only |
| `e` | hide feeds and folders without unread |
| `p` | READ pane on / off |
| `t` / `T` | next order: time → age → source → title; reverse it (or click a column title) |
| `v` | READ view of the feed: Auto → Feed → Text → Story |
| `i` | pictures of the feed in READ on / off |
| `+` `-` / `Ctrl+wheel`, `Ctrl-0` | font size, default size |
| `F9` | row spacing: light → normal → dense → insane |
| `F11` | mouse mode on / off |
| **Copy** | |
| `y` / `Ctrl-c` | copy the link (`Ctrl-c` with text marked in READ: that text) |
| `V` (READ focused) | mark whole lines: `j` `k` `gg` `G` extend, `y` / `Ctrl-c` copy, `Esc` ends |
| **Feeds** | |
| `F5` / `Ctrl-r` | refresh |
| `F2` (SOURCES) | rename the feed (`:ren`) |
| `Del` (SOURCES) | delete the feed or folder (asks) |
| menu key / `Shift-F10` (SOURCES) | the feed's menu, as on a right click |
| **Search and commands** | |
| `/` / `Ctrl-f` | full-text search (FTS5, live after a typing pause; `Esc` clears) |
| `/words > name` + `Enter` | saves the search as a row under / SEARCH in SOURCES (without a name: its words are it; an existing name gets the new words). `R`, `:go`, `:ren` and `:del` work on it |
| `:` | command line (below) |
| `Up` `Down` in `:` and `/` | earlier entries (this session); `Ctrl-w` / `Ctrl-u` delete a word / the line |
| `Ctrl-v` / `Shift-Insert` | paste into the command or search line |
| `,` | settings window |
| `?` / `F1` | help |
| `Esc` | closes help and choice lists, ends a marking, clears search / command line, else back to STORIES |
| **Choice lists** (`:add` with several feeds, Tab on an ambiguous name, `Ctrl-z`) | |
| `j` `k` / `↓` `↑`, `Enter`, `Esc` | choose, take (undo the chosen change), cancel |
| **Windows** (settings, feed menu, details, rename, notes) | |
| `Tab` `Shift-Tab` / arrows | next / previous element (Tab in code order, arrows by position; `←` `→` switch the settings tabs) |
| `Space` / `Enter` | press the element; `Enter` in the rename field = OK |
| `Ctrl-Enter` | settings: OK from any tab or field |
| `Esc` | closes an open drop-down, else the window |
| `Tab` / `Esc` (fetch log) | between filter box and log / close |

Dragging the mouse in READ marks text.

## Commands

| Command | Action |
|---|---|
| `:add <url> [folder]` | subscribe; a page address is searched for its feeds (see `blindSearch`), warns when already subscribed; the folder is created when missing, Tab takes the suggested one, default: the selected folder |
| `:del` | the selected feed with its stories (names the starred and read-later ones that go with it), or the selected folder (its feeds stay); asks first: `y` deletes, any other key keeps. If several feeds have the same name (also with `:del <name>`), a list with folder and address comes first |
| `:ren [old name] <new name>` | rename the selected feed, or the one with that name |
| `:mv <feed> <folder>` | move a feed (folder made when missing; undoable) |
| `:stats [name]` | statistics of the selected feed, or the one with that name |
| `:folder <name>` | new folder |
| `:import <file.opml>` | import an OPML file |
| `:export <file.opml>` | write every feed, in its folders (nested), as OPML; `:import` reads it back |
| `:go <name>` | select the feed, folder or category (ALL, STARRED, READ LATER, FEATURED, ERRORS, SEARCH, ALERTS) or saved search of that name in SOURCES (Tab completes; from 3 letters on), focus on its headlines |
| `:log` | the fetch log window (also Settings → Display → Fetch log) |
| `:site [name]` | the website of the named feed, else of the selected feed or story, in the browser |
| `:stale [days]` | the feeds without a story for that many days (90), stalest first, in a list: Enter goes there |
| `:mute <word>` | hide the headlines holding the word (ASCII case ignored) and mark them read, now and as they come; starred and read-later ones stay. `:mute` alone lists the words (kept in `settings.json` as `muted`) |
| `:unmute <word>` | show its headlines again (they stay read) |
| `:font [name] N` | font and size |
| `:view auto\|feed\|text\|story` | READ view of the feed; `:view default <view>` for feeds without their own |
| `:images on\|off` | pictures of the feed; `:images all on\|off` for every feed (over the setting per feed) |
| `:alert [name] [on\|off]` | a system message for new stories of the feed (Tab completes the name); those that arrive together share one, with the first headlines and the number of the others. What is fetched in the first minute after the start is listed in a window instead (feed and headline; Enter or a click goes to the story, Esc closes). Unread ones are also listed under ! ALERTS in SOURCES. Without a value it switches over. None for muted headlines. FeedMatrix has to run, minimized will do (then up to 30 s later). A click on the message brings the window back |
| `:layout [light\|normal\|dense\|insane]` | row spacing in every pane, roomy to tight; F9 cycles through them |
| `:mouse [on\|off]` | mouse mode |
| `:language [name]` | language of the program: `auto`, `en`, `de`, …; Tab lists the available ones, see [Languages](#languages) |
| `:theme [name]` | colours: blue / violet / teal / grass / amber, each `-dark` or `-light` (after Radix Colors), or `auto` |
| `:read` | mark the view read (the headlines loaded so far, see STORIES); in READ LATER it also empties the list (one undo step) |
| `:r`, `:<n>r` | like the keys `R`, `<n>R` |
| `:refresh` | refresh |
| `:settings` | settings window |
| `:settings <name> [value]` | set one setting; without a value it shows the current one |
| `:settings wrap\|bars\|rank\|markabove\|errors\|images\|mouse on\|off` | wrap headlines, 24-hour bars, rank feeds, mark above read, ⚠ ERRORS group, pictures for all feeds, mouse mode |
| `:settings featured N` | feeds listed under ★ FEATURED, 0-50 (default 10); 0 hides the group |
| `:settings navcols N` / `readpct N` / `workers N` | feed list width 20-60, READ width 30-80 %, fetch threads 1-16 |
| `:settings blindsearch off\|fast\|standard\|full` | how hard `:add` looks for feeds |
| `:settings language auto\|en\|de\|…` | like `:language` |
| `:settings font\|theme\|layout\|view …` | like `:font`, `:theme`, `:layout`, `:view default` |
| `:help` | help |
| `:q` | quit |

The command line lists the feed and folder names that fit what is typed; Tab completes. The command's name is completed too: once only one fits, its rest shows dimmed (`:ref` -> `:refresh`). `:settings` suggests the setting from 3 letters on (`:settings err` -> `errors`) and, after its name, the values it takes.

## Full text

Each feed has a READ view, switched with `v`, the View button or `:view` (kept in `feeds.json` as `view`); feeds without
their own use the default (Settings "READ view", `:view default`):

- **Feed**: only the feed's text, the page is never loaded (for feeds that carry the whole article).
- **Text**: the article page without pictures.
- **Story**: the article page with its pictures.
- **Auto**: the feed text when it is long (≥ 1200 characters) and has paragraphs, otherwise the page.

The feed text shows at once; a background thread loads the page for the selected story and the next two (a long feed
text without paragraphs only once selected). Results are cached in the `fulltext` table. Pictures are shown per feed
(off unless switched on: `i`, `:images on|off`, the feed's right-click menu, the Pictures button in mouse mode;
`:images all on|off` for every feed at once, over the setting per feed, which comes back when it goes off): the feed's
own picture of the story on top and those of the page text where they stand, at most as wide as the pane and 2/3 as
high. They are loaded in the background and kept in `images` next to the database (150 MB, least recently used go first).

## Fetching

Like the other programs FeedMatrix uses the feeddaemon when it runs (app id `feedmatrix`), or an external one; set in the
settings window (tabs Feeds and FeedDaemon). The daemon decides when feeds are fetched (quiet feeds back off to 2 h at
most); the Feeds tab shows its interval per feed. Without a daemon FeedMatrix fetches itself (`fetchWorkers` threads) at
start and every 15 minutes. The program icon turns its colours while fetching. "Fetch log" (Display tab) shows the
daemon's last lines for FeedMatrix's feeds, with a filter box.

## Settings window

`,` opens it: tabs Feeds, FeedDaemon, Display (font, size, READ view, word-wrapped headlines, pane widths, feed bars,
feed ranking, feed search, colours, "Open settings.json", "Fetch log") and System ("Start with Windows", a per-user Run
entry `feedmatrix`). The pane borders can also be dragged.

## Languages

FeedMatrix speaks every language that has a file `lang\feedmatrix-<language>.mo` next to `feedmatrix.exe`; German comes
with it, English is built in. The default `auto` takes the language of Windows. Change it with `:language de` (Tab lists them);
it applies at once. Commands, keys, setting names, the fetch log and the settings window (shared with reader2) stay English.

A new translation needs no build: open `lang\feedmatrix.pot` in [Poedit](https://poedit.net), translate, save as
`feedmatrix-fr.po` and put the `feedmatrix-fr.mo` made by Poedit into `lang`. `fr` also serves `fr_CA` and the like. Keep
`$1` and `$2`; a text without translation shows in English.

After a change of texts in the source, `nimble lang` renews the `.pot` and compiles every `lang/*.po` to its `.mo` (it needs
the compiler sources that come with Nim). New texts go into the `.po` files with Poedit ("Update from POT file").

## Files

`%APPDATA%\feedmatrix\feedmatrix.db` (feeds, stories, full-text cache), `feedstate.json` (HTTP/backoff state per feed),
`feeds.db` (the local daemon's deliveries), and two files that are kept in step with the running program:

- `settings.json`: `font`, `fontSize`, `readView` (`auto` / `feed` / `text` / `story`), `theme` (also `auto`: light / dark as Windows is set), `mouseMode`, `wrapHeadlines`, `navCols`, `readPct`,
  `layout` (`light` / `normal` / `dense` / `insane`), `feedBars`, `rankFeeds`, `featuredCount` (0-50, default 10), `showErrors` (default `true`), `markAboveRead` (a click on a headline marks those above it read), `collapsed` (closed folders), `sort`, `lastSource` (the source shown at exit), `fetchWorkers`,
  `feedDaemon` (`auto` / `never` / `remote`), `daemonUrl`, `daemonToken` (DPAPI-encrypted), `daemonInsecure`, `imagesAll`
  (pictures for every feed), `alerts` (addresses of the feeds with an alert), `blindSearch` (`off` / `fast` / `standard` / `full`: how many well-known feed paths `:add`
  tries on a site whose pages name no feed). Unknown keys survive.
- `feeds.json`: the subscriptions, `{"folders": [["News", "Tech"]], "feeds": [{"url": "...", "title": "...", "folder": ["News", "Tech"], "images": true, "view": "text"}]}`
  (`images`: pictures in READ, missing = off; `view`: READ view, missing = the default). A feed may also be a plain address string.

A watcher (ReadDirectoryChangesW) sees edits of either file while FeedMatrix runs and applies them after a short settling time; changes made
in FeedMatrix (`:add`, `:del`, `:folder`, `:import`, the settings window, feeds the daemon knows) are written to the files at once.
A file that is not valid, or a `feeds.json` without any usable feed while feeds exist, is ignored (status line says so). A feed
that is missing from `feeds.json` is deleted with its stories, a folder that is missing goes too. The files are written to a
`.tmp` next to them and renamed; a broken `settings.json` is saved as `settings.json.bad` before FeedMatrix replaces it.
