# SignalGrid (Node.js)

Keyboard-first, ultra-dense RSS/Atom terminal. Node.js + TypeScript with its own cell-buffer renderer (no UI framework): the screen is
drawn into a grid and only the cells that changed are written (truecolor, synchronized output), so it stays fast and flicker-free
in large terminals such as Tabby. Search / command line, pickers, spinners and mouse handling are built in.
Port of [`../Windows`](../Windows) (Nim + Direct2D); same layout, keys, ranking and file formats.

```
npm install
npm start                    # tsx src/cli.ts
npm run build && node dist/cli.js
npm test                     # vitest
```

Needs Node >= 20 and an interactive terminal (UTF-8, 256 colours; a width of 120+ columns shows the INTEL pane).
Flags: `--offline` (no network), `--synth N` (N fake stories, never persisted), `--no-mouse`, `--help`.

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, story / unread / feed-health totals, spinner while fetching |
| Left: SOURCES | categories and feeds, health dot, unread count, 24 h sparkline per feed |
| Center: STORIES | age (heat-coloured), source, `×N` cross-source coverage, `AI` score, headline. Watch-list hits are orange |
| Right: INTEL | selected story, summary, other sources covering the same topic, feed activity |
| Bottom | mode chip, search / command line, status messages, AI status |

## Keys

`j k` / arrows move, `gg G` first/last, counts (`5j`, `12G`), `Ctrl-d/u` half page, PgUp/PgDn, Home/End, `h l` / Tab / ← → switch pane,
`Enter`/`o` open (marks read), `m`/Space toggle read, `M` mark view read, `s` star, `S` starred view, `u` unread only, `n N` next/prev unread,
`w` sort by AI score (coverage without AI) / time, `y` copy link, `p` toggle intel, `r` refresh all, `R` refresh scope (`Ctrl-L` = `r`),
`/` or `Ctrl-F` live filter (Enter keeps it, Esc clears it), `:` command, `?` / `:help` help. `Esc` clears the filter, then unread-only, then returns to the stories pane.

Column sorting: `a` age, `f` source, `x` coverage, `i` AI, `t` headline; the same key again reverses. `[by <column>]` and an arrow show the active sort.

Commands: `:add <url> [CAT] [name]` (without a category a picker opens), `:del` (confirmation picker), `:watch kw...`,
`:sort [hot|time|age|source|cover|ai|title]` (bare `:sort` opens a picker), `:interval S`, `:read`, `:refresh`,
`:daemon remote <url> <token> [insecure] | local | never | test`, `:ai [on|off|key k|model m|url u|api openai|anthropic|rerate|status]`
(bare `:ai` opens a picker), `:q`.

## AI rating (optional, off by default)

Identical to the Windows version: all unrated stories of a refresh go out in one request; the model returns category, importance 1-10,
a one-line summary, a neutral headline, a `story_ref` that folds reports of the same event together, a timeless flag and a content type.
Ranking = AI score + bonuses (up to +2 cross-source coverage, up to +1 freshness, +1 breaking/analysis; together capped at +2) minus the staleness penalty (roundups capped at 5, no upper clamp; the UI shows 1-10). Advertising is hidden locally.
Configure in `feeds.txt` (`@ai on`, `@aiapi openai|anthropic`, `@aiurl`, `@aimodel`, `@aikeyenv VAR` or `@aikey`, `@aijson`, `@aimaxtokens`,
`@aiheader`, `@ailang`, `@aibatch`, `@aiage`, `@aisnippet`, `@aitimeout`, `@aiminscore`, `@aiinterests`, `@ignore`, `@aiexclude`); see the examples in `feeds.txt`.
Ignore list: `:ignore <word...>` / `:unignore <word...>` hide headlines (or AI categories) containing a word, `:ignore` alone shows the list.
An entry in slashes is a case-insensitive regular expression and may contain spaces: `:ignore /^show hn/`. A bad expression is refused
(`bad regex: ...`). Saved as one `@ignore <entry>` line per entry; the older `@aiexclude <words...>` is still read.
Headlines, snippets and your interests leave the machine for the configured endpoint. Daily token counters are kept in `ai-usage.txt`.

## External feeddaemon

`@feeddaemon remote https://host:8765 <token> [insecure]` in `feeds.txt` (or `:daemon remote ...`, then restart) makes SignalGrid pull articles from the
Linux feeddaemon over HTTP (`POST /rpc`, bearer token): register, list/set feeds, `articles` after the last seen id, `ack`. The status shows
"External feed daemon active"; if the daemon or token fails, SignalGrid falls back to its own fetching and retries. The token is stored in plain text.
`:daemon test` checks the connection. **Not ported:** the local Windows pipe daemon (`feeds.db`); on Windows use the Nim version for that.

## Files

Data folder: `%APPDATA%\SignalGrid` (Windows), `~/.config/signalgrid` (elsewhere), or `$SIGNALGRID_HOME`. The files are the same formats the Nim
version uses, so both can share a folder: `feeds.txt` (feed list + `@directives`, seeded from the `feeds.txt` next to this README on first start),
`cache.tsv` (stories + read/star state + AI ratings), `ai-usage.txt`.

## Differences from the Windows version

- No font / DPI commands (`:font` only says so); the terminal decides.
- Mouse: click selects, double click opens, column titles sort, wheel scrolls (Shift+drag selects text in most terminals).
- The local pipe feeddaemon is not supported (see above).
- Startup/idle numbers of the Direct2D build do not apply.

## Source map

`src/feedparse.ts` (RSS/Atom/RDF), `analytics.ts` (coverage, related), `ai.ts` (prompt, response, ranking), `daemon.ts` (HTTP daemon client),
`config.ts` (feeds.txt / cache.tsv), `store.ts` (state + keys), `engine.ts` (fetch pool, AI runner, daemon link), `commands.ts`, `tui/screen.ts` (cell buffer + diff output), `tui/view.ts` (drawing), `tui/input.ts` (keys, mouse), `tui/app.ts` (terminal session, line editing, pickers).
