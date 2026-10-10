# SignalGrid

Keyboard-first, ultra-dense RSS/Atom terminal for Windows. Nim + Win32 + Direct2D/DirectWrite, no GUI dependencies.

```
nimble build      # or: nim c -d:release --app:gui -d:strip --opt:size src/signalgrid.nim
build\signalgrid.exe
```

Needs Nim >= 2.0 and `winim` (`nimble install winim`). Output is a ~330 KB exe.

## Layout

| Zone | Content |
|---|---|
| Top strip | clock, 48 h volume sparkline, story/unread/feed-health totals |
| Left: SOURCES | categories and feeds, health dot, unread count, 24 h sparkline per feed |
| Center: STORIES | age (heat-coloured), source, `×N` cross-source coverage, headline. Watch-list hits are orange |
| Right: INTEL | selected story detail, summary, other sources covering the same topic, feed activity |
| Bottom | mode chip, search / command line, status messages |

## Keys

`j k` / arrows move, `gg G` first/last, `5j` `12G` counts, `Ctrl-d/u` half page, `h l`/`Tab` switch pane,
`Enter`/`o` open (marks read), `m`/`Space` toggle read, `M` mark view read, `s` star, `S` starred view,
`u` unread only, `n N` next/prev unread, `w` sort by AI score (coverage without AI), `y` copy link, `p` toggle intel,
`r` refresh all, `R` refresh scope, `+ -` / `Ctrl+wheel` font size, `/` live filter, `:` command, `?` help.

Commands: `:add <url> [CAT] [name]`, `:del`, `:watch kw...`, `:sort hot|time`, `:font [name] N`,
`:interval S`, `:read`, `:refresh`, `:daemon ...`, `:ai ...`, `:q`.

## AI rating (optional, off by default)

With `@ai on` and a configured provider SignalGrid lets a chat model rate new headlines (ported from Newsboard). No provider
is built in: url, model and key come from `feeds.txt`, and any OpenAI-compatible server (OpenAI, Mistral, Groq, OpenRouter,
Ollama ...) or Anthropic works.
All unrated stories of a refresh go out in one request (`id|source|age|title|snippet`); the model answers with strict JSON:
category, importance 1-10, a one-line summary, a neutral headline, a `story_ref` that folds reports of the same event
together, a timeless flag and a content type (`breaking`, `analysis`, `roundup`, `sponsored`, `standard`).

- The list gets an `AI` column with the effective score: AI score + up to +2 for cross-source coverage, +1 under 6 h,
  -2 over 24 h (unless timeless), +1 for breaking/analysis, roundups capped at 5, clamped to 1-10. `w` / `:sort hot`
  then sorts by that score, then coverage, then time. INTEL shows score, category, content type, headline and summary.
- Without a key (or with `@ai off`, `--offline`) nothing is sent and the ranking is the plain `×N` coverage as before.
  Unrated stories use a local heuristic (coverage x freshness, at most 7). Advertising ("Anzeige:", "[Werbung]") is
  rated locally and hidden without costing a token. A failed request counts one try per story (two at most).
- Ratings are kept in `cache.tsv`; a story is rated once. `:ai rerate` re-rates the newest batch.
- Provider directives in `feeds.txt` (a ready-made list of examples is in the shipped `feeds.txt`):
  `@ai on|off`, `@aiapi openai|anthropic` (request style, default `openai` = chat completions; `anthropic` = messages API),
  `@aiurl <base url>` (`/chat/completions` or `/messages` is appended), `@aimodel <name>`, `@aikeyenv <VARIABLE>` (the key is
  read from this environment variable) or `@aikey <key>` (plain text; `none` sends no credentials, for local servers),
  `@aijson schema|object|none` (structured output of the openai style: strict `json_schema`, plain `json_object`, or only the
  prompt; use `object`/`none` for servers without `json_schema`), `@aimaxtokens <n>` (answer limit, 4096),
  `@aiheader <Name>: <value>` (extra header, repeatable). Nothing is preset: without url, model and key the AI stays off and
  the status line says what is missing.
- Tuning (all optional): `@ailang` (language of category/summary, `English`), `@aibatch` (40), `@aiage` (36 h, 0 = no limit),
  `@aisnippet` (200 chars of teaser, 0 = title only), `@aitimeout` (60 s), `@aiminscore` (hide rated stories below it),
  `@aiinterests <free text>`, `@aiexclude <terms...>` (hidden, never sent).
- The status line at the bottom right shows `AI <model>  N rated  today in 12.3k (64% cached)  out 1.2k` (`AI rating...` during a
  request, a warning after a failed one, `AI: no key - local ranking` when something is missing). The counters are per day and
  survive restarts (`ai-usage.txt`); the text is dropped when the window is too narrow. The top strip no longer shows the AI.
- Commands: `:ai on|off`, `:ai key <k>`, `:ai model <m>`, `:ai url <u>`, `:ai api openai|anthropic`, `:ai rerate`, `:ai status`.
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

## Files

`feeds.txt` in the project folder is the default feed list (no feeds are compiled in). On first start it is copied from next to
the exe (or the folder above `build/`) to `%APPDATA%\SignalGrid\feeds.txt`; without it SignalGrid starts empty (`:add <url>`).
`%APPDATA%\SignalGrid\feeds.txt` (feed list, `@watch`, `@interval`, `@font`, `@ai...`) and `cache.tsv` (stories + read/star state + AI ratings).

## Flags

`--offline` (no network), `--timing` (writes startup/frame timings to `timing.txt`), `--synth N` (N fake stories, never persisted),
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

`tests/fetch_all.nim` fetches and parses every default feed live. `tests/test_ai.nim` tests the AI logic offline
(`nim c -r tests/test_ai.nim`).
