# SignalGrid

Keyboard-first, ultra-dense RSS/Atom terminal for Windows. Nim + Win32 + Direct2D/DirectWrite, no GUI dependencies.

```
nimble build      # or: nim c -d:release --app:gui -d:strip --opt:size src/signalgrid.nim
build\signalgrid.exe
```

Needs Nim >= 2.0 and `winim` (`nimble install winim`). Output is a ~330 KB exe.

The program is split into `../common` (platform-neutral: `app.nim` with state, commands, keys and drawing, plus `types`, `feedparse`, `analytics`, `ai`, `daemonfeed`), `Windows` (this directory: `src/signalgrid.nim` window procedure, `gfx.nim` Direct2D, `http.nim` WinHTTP, `platform.nim`) and `../Linux` (GTK 4 version).

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, story/unread/feed-health totals |
| Left: SOURCES | categories and feeds, health dot, unread count, 24 h sparkline per feed |
| Center: STORIES | age (heat-coloured), source, `×N` cross-source coverage, headline. Watch-list hits are orange |
| Right: INTEL | selected story detail, summary, other sources covering the same topic, feed activity |
| Bottom | mode chip, search / command line, status messages |

The story list shades every second row very slightly and lights up the row under the mouse pointer (selection keeps its own colour).

## Keys

`j k` / arrows move, `gg G` first/last, `5j` `12G` counts, `Ctrl-d/u` half page, `h l`/`Tab` switch pane,
`Enter`/`o` open (marks read), `m`/`Space` toggle read, `M` mark view read, `s` star, `S` starred view, `b` read later, `B` later view,
`u` unread only, `n N` next/prev unread, `w` sort by AI score (coverage without AI) / time, `y` copy link, `p` toggle intel,
`r` refresh all, `R` refresh scope, `+ -` / `Ctrl+wheel` font size, `/` live filter, `:` command, `?` help.

Sorting by column: click a column title (AGE, SOURCE, ×, AI, HEADLINE) or press `a` `f` `x` `i` `t` (age, feed, coverage, AI, title);
the same column again reverses the order. The active column shows an arrow (▲ ascending, ▼ descending) and `[by <column>]` appears
next to the pane title. First order: age newest first, source and headline A-Z, coverage and AI highest first. `w` or `:sort time`
go back to the default order; `:sort age|source|cover|ai|title` does the same as the keys.

Commands: `:add <url> [CAT] [name]`, `:del`, `:watch kw...`, `:sort hot|time`, `:font [name] N`, `:dense normal|light`, `:theme [name]`,
`:interval S`, `:read`, `:refresh`, `:daemon ...`, `:ai ...`, `:ignore`, `:unignore`, `:q`.

## Ignore list

Headlines whose title contains an ignored word are hidden, with or without the AI (they are never sent to it either).
`:ignore <word...>` adds, `:unignore <word...>` removes, `:ignore` alone shows the list. A plain word matches inside the title
(case-insensitive); an entry in slashes is a case-insensitive regular expression and may contain spaces:
`:ignore /^show hn/`, `:ignore /\bcrypto(currency)?\b/`. A bad expression is refused (`bad regex: ...`). The list is saved as
one `@ignore <entry>` line per entry in `feeds.txt`; the older `@aiexclude <words...>` is still read.

## AI rating (optional, off by default)

With `@ai on` and a configured provider SignalGrid lets a chat model rate new headlines (ported from Newsboard). No provider
is built in: url, model and key come from `feeds.txt`, and any OpenAI-compatible server (OpenAI, Mistral, Groq, OpenRouter,
Ollama ...) or Anthropic works.
All unrated stories of a refresh go out in one request (`id|source|age|title|snippet`); the model answers with strict JSON:
category, importance 1-10, a one-line summary, a neutral headline, a `story_ref` that folds reports of the same event
together, a timeless flag and a content type (`breaking`, `analysis`, `roundup`, `sponsored`, `standard`).

- The model rates importance with two decimals (1.00-10.00, stored that way in `.cache.tsv`). SignalGrid ranks with a fine-grained
  value: AI score + bonuses (up to +2 for cross-source coverage, up to +1 freshness for a new story fading to 0 at 6 h, +1 for
  breaking/analysis) which together are capped at +2, then minus the staleness penalty (nothing up to 24 h, then fading to -2 at
  48 h, not for timeless stories); roundups capped at 5. The fine value has no upper clamp, so top stories keep their order. The
  interface shows only the whole number, clamped to 1-10, in the `AI` column and in INTEL; `w` / `:sort hot` and the AI column sort by the fine value,
  then coverage, then time. INTEL shows score, category, content type, headline and summary.
- Without a key (or with `@ai off`, `--offline`) nothing is sent and the ranking is the plain `×N` coverage as before.
  Unrated stories use a local heuristic (coverage x freshness, at most 7). Advertising ("Anzeige:", "[Werbung]") is
  rated locally and hidden without costing a token. A failed request counts one try per story (two at most).
- Ratings are kept in `.cache.tsv`; a story is rated once. `:ai rerate` re-rates the newest batch.
- Provider directives in `feeds.txt` (a ready-made list of examples is in the shipped `feeds.txt`):
  `@ai on|off`, `@aiapi openai|anthropic` (request style, default `openai` = chat completions; `anthropic` = messages API),
  `@aiurl <base url>` (`/chat/completions` or `/messages` is appended), `@aimodel <name>`, `@aikeyenv <VARIABLE>` (the key is
  read from this environment variable) or `@aikey <key>` (plain text; `none` sends no credentials, for local servers),
  `@aijson schema|object|none` (structured output of the openai style: strict `json_schema`, plain `json_object`, or only the
  prompt; use `object`/`none` for servers without `json_schema`), `@aimaxtokens <n>` (answer limit, 4096),
  `@aiheader <Name>: <value>` (extra header, repeatable). Nothing is preset: without url, model and key the AI stays off and
  the status line says what is missing.
- Tuning (all optional): `@ailang` (language of the category, `English`), `@aitextlang` (language of summary and headline, default `original` = the
  language of each story's title; or a fixed one such as `English`), `@aikeywords on|off` (default on: the model adds 2-4 English
  keywords per rated story, +10-15 output tokens each, so coverage `×N` and clustering also recognise the same event across
  languages; stored in the cache. Reports sharing 3 keywords within 24 h show as one row (German and English keywords meet by their word stems), and merge requests of up to 40 headlines, taking turns with the rating requests, ask the model which rows of the last 48 h are the same event; without the AI, reports whose headlines share enough rare word stems show as one row), `@aibatch` (40), `@aiage` (36 h, 0 = no limit),
  `@aisnippet` (200 chars of teaser, 0 = title only), `@aitimeout` (60 s), `@aiminscore` (hide rated stories below it),
  `@aiinterests <free text>`, `@aiexclude` / `@ignore` (see Ignore list).
- The status line at the bottom right shows `AI <model>  N rated  today in 12.3k (64% cached)  out 1.2k` (`AI rating...` during a
  request, a warning after a failed one, `AI: no key - local ranking` when something is missing). The counters are per day and
  survive restarts (`.ai-usage.txt`); the text is dropped when the window is too narrow. The top strip no longer shows the AI.
- Commands: `:ai on|off`, `:ai key <k>`, `:ai model <m>`, `:ai url <u>`, `:ai api openai|anthropic`, `:ai min 0-10` (hide rated headlines below that score, saved as `@aiminscore`; without a number it shows the current value), `:ai rerate`, `:ai status`.
  A key typed with `:ai key` is stored in plain text in `feeds.txt`; `@aikeyenv` keeps it out of the file.
- The request runs on its own thread (one in flight); the render path never waits for the network. Headlines, snippets and
  your interests leave the machine for the configured endpoint.

## Feeddaemon

By default SignalGrid uses the local Windows feeddaemon when it runs and otherwise fetches itself. To use the external
(Linux) feeddaemon over HTTP(S) instead, create a token there (`feeddaemon token create signalgrid`) and either add
`@feeddaemon remote https://host:8765 <token> [insecure]` to `feeds.txt` or type `:daemon remote <url> <token> [insecure]`
(`insecure` accepts a self-signed certificate). `:daemon test` checks the connection, `:daemon local` / `:daemon never`
switch back; changes apply after a restart. The status line then reads "External feed daemon active"; if the server or the
token fails, SignalGrid falls back to its own fetching. The token is stored in plain text in `feeds.txt`.

`feeds.txt` and the daemon's feed list are kept in step at every start (local and external daemon alike): feeds the file lists
but the daemon lacks are subscribed, feeds the daemon holds and the file lacks are appended (category MISC), and a feed you
deleted from `feeds.txt` by hand since the last run is unsubscribed at the daemon instead of being taken back (`.daemon-feeds.txt`
remembers what was in step; other programs' feeds at the daemon are never touched). `:add` and `:del` talk to the daemon directly.

## Files

`../common/feeds.txt` is the default feed list (no feeds are compiled in). On first start it is copied from
next to the exe, the folder above `build/` or `../common/` to the folder of the exe; without it SignalGrid starts empty (`:add <url>`). Config and state live next to the
exe: `feeds.txt` (feed list, `@watch`, `@interval`, `@font`, `@ai...`, `@ignore`) and the state files `.cache.tsv` (stories + read/star
state + AI ratings and keywords), `.ai-usage.txt` (today's token counters), `.daemon-feeds.txt` (feeds in step with the daemon),
plus `feeds.db` (the local daemon's deliveries) and `timing.txt` (only with `--timing`). The program needs write access to that
folder. An existing setup in `%APPDATA%\SignalGrid` is copied over once, the old files stay as a backup.

## Flags

`--offline` (no network), `--min-ai N` (hide AI-rated headlines below N for this run, 0-10; `@aiminscore` is the saved equivalent), `--timing` (writes startup/frame timings to `timing.txt`), `--synth N` (N fake stories, never persisted),
`--gpu` (hardware Direct2D target instead of the default software rasteriser).

## Measured (this machine, Win10, release build)

| Target | Result |
|---|---|
| < 16 ms per keypress | median 10 ms/frame with 5,000 stories (430 frames) |
| Zero idle CPU | 0.00 s over 10 s idle (one 30 s housekeeping timer) |
| < 25 MB with 5,000 stories | 25.3 MB private working set; about 16 MB with a real 370-story load after trim |
| < 80 ms cold start | not met: first frame at ~180-270 ms. A bare empty Win32 window costs ~100 ms to show here |

Notes: rendering uses a Direct2D HWND target (software rasteriser by default: lower RAM and faster startup than the GPU path here).
DirectComposition / Acrylic / Mica are not implemented: they need a D3D11 swap chain, which costs the memory and startup budget above.
The window gets a dark title bar (and a matching caption colour on Windows 11).

`../common/tests/fetch_all.nim` fetches and parses every default feed live. `../common/tests/test_ai.nim` tests the AI logic offline
(`nim c -r --path:src ../common/tests/test_ai.nim`).
