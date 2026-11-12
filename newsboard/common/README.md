# Newsboard

Calm RSS/Atom board (Nim): a static list with a hero story, 5-7 compact rows and category tabs. No scrolling.
One code base, four folders:

| Folder | Contents |
|---|---|
| `common/` | everything both programs share: model, ranking, AI client, storage, translations, the board view (layout, drawing against a canvas interface, input handling), the controller (`controller.nim`), unit tests, documentation |
| `Windows/` | the Windows program: Win32 window, Direct2D/DirectWrite canvas, Dear ImGui dialogs, WinHTTP, named-pipe feeddaemon client |
| `Linux/` | the Linux program: GTK 4 window, Cairo/Pango canvas, GTK dialogs, std/httpclient, Unix-socket feeddaemon client, `.desktop` file |
| `Wayland/` | the Linux program for Wayland / KDE Plasma: Qt 6 window with KWin's blur, QPainter canvas, Qt dialogs, window place and "always on top" through KWin, tray, portal colours (see `Wayland/README.md`) |

The platform folders only hold what cannot be shared: a window, a canvas that implements the drawing primitives named in
`common/src/ui/boardview.nim`, the settings dialogs, and the `AppOps` / hooks (`platform.nim`) the controller calls.
Build instructions: `Windows/newsboard.nimble` (`nimble build` -> `newsboard.exe`) and `Linux/README.md` (`nimble build` -> `newsboard`).
Unit tests: `nimble test` in either folder runs the tests of `common/tests` on that platform's libraries.

Paths below are the Windows ones; on Linux the data lives in `$XDG_CONFIG_HOME/newsboard` (default `~/.config/newsboard`).

## Configuration (`%APPDATA%\newsboard\`, created on first start; right-click the window to open them)
- `feeds.json` - `{"feeds": [{"url", "name", "enabled"}]}` (a `feeds.json` next to the exe takes precedence; the old `categories` /
  `category` fields are still read but ignored: the AI assigns the categories).
- `settings.json` - refresh interval, window position and the `ai` block.
- `seen.json`, `articles.json`, `feedstate.json` - dedup history, article cache incl. AI ratings, HTTP cache state.

## AI prioritisation (optional)
Set `ai.apiKey` in `settings.json` or the environment variable `OPENAI_API_KEY` (default model `gpt-4o-mini`,
`ai.baseUrl` can point at any OpenAI-compatible endpoint). Only articles not seen before are sent, all in one
request (source, title, 200-char teaser), answered as strict JSON: `category`, `importance_score` (1-10),
`one_line_summary`. The hero is the highest-scored article of the last 24 h (stories older than 6 h lose 0.25 rank points per hour, timeless ones excepted, so a fresh story of similar score takes over); once chosen it stays for at least
`heroHoldHours` (settings.json, default 3, 0 = off) unless another story reaches effective score `heroBreakScore` (default 10) and outscores it. Without a key, or on any AI
error, unrated stories are ranked locally (status bar: "KI aus - lokale Sortierung"): number of independent publishers covering
the story within 24 h x freshness, capped below the AI's top ratings; a failed article is retried at most twice.

Beyond the score, the same request clusters articles about the same event across feeds (also against
recently rated ones, sent as context): the story shows once, with the other sources listed ("auch: Heise, Zeit"),
and gets +1 score per extra source (max +2). Important stories and clusters get a neutral AI-written headline.
Optional in the settings window: a one-sentence reason per score ("Warum: ...", costs output tokens) and a
minimum score below which rated stories are hidden (status bar: "N ausgeblendet").

Signals instead of raw numbers: stories with the top effective score (10) get an orange "Eilmeldung" pill (hero) or accent bar (rows);
stories covered by several publishers show an "N Quellen" pill, which unfolds the other sources under the hero headline (click a
source to open it); a ▲ marks stories whose score rose by >= 2 within 3 h (history in `trend.json`).

Settings window (gear icon), three tabs: **Feeds** (add, remove, enable/disable, rename; saved to `feeds.json` with OK and fetched at once; a new address is fetched and parsed
first and only added when it is a real RSS/Atom feed, named after the feed's own title, otherwise the reason is shown),
**KI & Bewertung** (provider, AI on/off, API key, model, interests, minimum score, clicks) and **Kategorien** (the preferred
categories). "Erweiterte Einstellungen…" opens the rarely used options (score reasoning, re-rate all,
learned topics, clear click history, reset learned topics) and, in the tab *Darstellung*, radio buttons for the colour scheme (Dunkel / Hell / Automatisch = follow Windows;
`theme` in `settings.json`: `dark`, `light` or `auto`) and a slider for the main window's opacity
(`windowOpacity`, 30..100 %, default 74). Both preview live on the main window and are kept with OK; dialogs that are already open
switch on their next opening. Changes in that window only take effect with OK in the settings window;
the data actions (clear history, reset topics / categories, re-rate) act at once. Both windows use the main window's glass look (blurred
desktop, tinted surface, palette of the system theme); their controls are drawn by Dear ImGui (see below).

Reader feedback: right-click a story (hero or row) for "Merken - mehr davon" / "Ausblenden - weniger davon" (`signals.json`; a dismissed
story disappears for good). Together with clicks, the AI condenses these into short topic lists (`topics.json`:
`user_interests.boost_topics` / `suppress_topics`, one small request after >= 6 new signals, at most every 6 h) that are sent with every
rating request ("Meine Klicks beruecksichtigen" switches this off). The learned topics can be viewed and reset in the settings window.

If the feed names no picture for the hero (and no other publisher of the story does), the article's own page is fetched once
and its `og:image` (or `twitter:image` / `image_src`) is used; the url is remembered in `articles.json`.

Without the AI (or until a story is rated) the order is not only mentions x freshness: a local interest profile (`localrank.nim`) lifts
stories whose title words and source the reader clicked or saved and lowers those he dismissed (up to +-2 points, from 5 events on, with the
same 14-day recency weighting), and a model learned from the AI's earlier ratings (mean score per source and title word, shrunk towards the
mean, from 15 rated stories on) replaces the fixed base score. Both only touch unrated stories and stay below the AI's top ratings (cap 7).

Two more local signals for unrated stories: the editors' placement (a feed whose order is clearly not chronological counts as
editorially sorted; its first 3 places, or 2 h within the first 6, give +1) and the story's dynamics (3 publishers within 2 h of a
story at most 3 h old give +1). The rising arrow now also works for unrated stories, with a history of their own.

Categories (the tabs) are created and kept up to date by the AI: it assigns every rated article a short category, reusing the existing
ones and adding a new one only while tab places are free (at most 8 tabs besides "Alle"; a category needs 2 articles from the last 48 h,
the order is kept in `categories.json`). In the settings window the reader can add *preferred categories* (one per line, `ai.preferredCategories`):
they are always the first tabs, the AI sorts stories there first, and their stories get +1 score. The opposite, *Seltener anzeigen*
(`ai.avoidedCategories`), gives -1 score. *Ausschließen* (`ai.excludedTerms`, default `Sport` and `Fußball`; an emptied list stays empty) hides stories completely: an entry hits the AI's category
(case-insensitive) or a word in the title (word start, at least 3 characters: "Sport" hits "Sportler", not "Transport"). Excluded stories are
not sent to the AI, get no tab and show up again when the entry is removed; the status bar counts them. Without AI only "Alle" and the
preferred tabs exist.

The hero shows the importance as ten dots (●●●●●●●●●○ = 9 of 10) and as a thin bar along the top edge of the card whose width follows the
score; from 8 on both turn orange.

The ▲ arrow (score climbing: >= 2 points within 3 h) has a tooltip with the real numbers ("von 5 auf 7 gestiegen, seit ca. 2 Std").

The rows under the hero show only the title and age; hovering a row shows a tooltip with its source pills (the story's publishers)
and the short text (AI one-liner, else the teaser), always above the headline; if the feed names a picture for the story it is shown
left of the text.

The hero shows as much article text as fits (up to ~500 characters): the feed's full content (`content:encoded` / Atom `<content>`)
when the feed provides it, else the AI one-liner or the teaser.

The rows below the hero are picked by score, age and topic: between stories of similar score (about one point apart)
the one from a topic not yet on screen wins; a clearly more important story still beats variety.

Scores age live: stories under 6 hours old get +1, stories over 24 hours old lose 2 (exclusive interviews and deep
analyses flagged `timeless` by the AI are exempt); this also drives the hero choice and the minimum-score filter.

The AI also classifies each article (`breaking`, `analysis`, `roundup`, `sponsored`, `standard`): sponsored
posts are hidden, link dumps / weekly reviews / podcast episodes are capped at score 5, breaking news and analyses get +1.
A story counts as covered by several sources only when they come from different publishers (domains), not just different feeds.

Near-identical copies of an article (agency reprints) are folded into the existing story before the AI is asked:
same normalised title, or >= 85 % word-bigram overlap of title + teaser. They are never sent to the AI and work with the AI off.

Junk handling (src/junk.nim): advertising markers at the start of a title/teaser ("Anzeige:", "[Werbung]", ...) are
classified locally as sponsored, podcast episodes without a description as low-value roundups (neither goes to the AI),
paywall calls ("Lesen Sie weiter mit Abo") are cut out of teasers. `minTeaserChars` in settings.json (default 0 = off)
drops items with a shorter description; careful, headline-only feeds exist.

Optional (`ai.embeddings: true` in settings.json, off by default): new articles are vectorised with one cheap embeddings
request (`text-embedding-3-small`, 256 dimensions) and folded into the story of their most similar neighbour at cosine
>= `ai.clusterThreshold` (default 0.82; the ranking LLM then only sees the lead article). The AI's own clustering keeps
working if this stage is off or fails. The threshold has not been tuned against real OpenAI vectors yet.

Articles older than `ai.maxAgeHours` (default 36, 0 = no limit) are never sent to the AI; they stay visible, unrated.

Only the headline and the start of the plain-text teaser go to the AI: `ai.snippetChars` (default 200, 0 = title only, max 800); the cut prefers a sentence end, else a word boundary.

Token diet: the answer schema uses one-letter field names, one-line summaries are only requested from score 6 on (rows
show titles only), only recent stories related to the new articles are sent as clustering context, and the request is ordered
so that the static prefix (system prompt, schema, categories, interests) is identical between calls and can be cached by the API.
The status bar shows today's consumption ("heute 9,4k Tokens (62 % gecacht)"; kept in usage.json).

## Language (translations)
User guides: `Anleitung.md` (German), `Manual.md` (English). Guide for translators: `Translating.md`.

The program's texts are English; every other language is a gettext catalogue `lang/<code>.po` (German is built into the exe,
`lang/de.po`). More languages are plain files in a `lang` folder next to the exe or in `%APPDATA%\newsboard\lang`: no code change,
no rebuild. `language` in `settings.json` is `auto` (default: the Windows display language, matched by locale name: `de-AT` ->
`de`, `pt-PT` -> `pt-BR`, else English) or a language code; an unknown code works like `auto`. The settings window offers the
choice in *Erweiterte Einstellungen / Advanced settings -> Darstellung / Appearance* (live preview, kept with OK).

In code: `tr("English text")`, `trf("... {0} ...", x)`, `trn("{0} story", "{0} stories", n)`, `trc(context, text)`
(`src/i18n.nim`); the text must be a string literal. `nim r tools/mkpot.nim` regenerates `lang/newsboard.pot` from the source
(`--check` only verifies it), and the tests fail when the template is stale or `de.po` has gaps or leftovers. Worker threads never
call `tr`: the AI request gets its prompts as a value (`aiservice.PromptTexts` from `promptTexts()`). The prompts are always English and
are not part of the catalogues; only the answer language is named in them (`languageName()`, the `X-Language-Name` of the catalogue), so
every new language works without a prompt translation and the cached prompt prefix only changes when the language does. Stored data stays language-neutral: `AllTab` ("Alle") is the
internal id of the first tab and `FallbackCategory` ("Sonstiges") the stored fallback category; only the display (`allTabLabel()`,
`displayCategory()`) is translated, and `cleanCategory` maps an English "Other" answer back to the fallback. Already rated stories
keep their old-language texts until re-rated. The feed-source line of the shared feeddaemonclient is German;
`daemonfeed.localizeFeedText` translates its known phrases.

## Build
`nimble install` then `nimble build` in `Windows/` (-> `newsboard.exe`), `nimble test`.
Network code, feed parsing and the Direct2D plumbing are adapted from the sibling MidashiGawa project.

The settings windows are drawn with [Dear ImGui](https://github.com/ocornut/imgui) (MIT; sources in `vendor/imgui`, see `vendor/README.md`),
compiled statically into the exe through a small C++ bridge (`vendor/bridge.cpp`, `src/ui/imguilite.nim`). The build needs the
C++ half of the mingw toolchain that ships with Nim; at run time the exe uses the system's `d3dcompiler_47.dll` (DirectX shader compiler).

## Feed daemon (optional)
With the feeddaemon running (`feeddaemon/Windows`, `app_id` `newsboard`) the board reads the articles it delivers into
`%APPDATA%\newsboard\feeds.db` and acknowledges them; without it the own feedcore fetch runs as before. The second
status line names the active way; the Debug button lists the daemon's per-feed state. `settings.json`: `"feedDaemon": "never"`
turns the search off. Details: `common/Windows/feeddaemonclient/README.md`. Extra test: `tests/test_daemon.nim`.
The settings window's **FeedDaemon** tab shows whether a local daemon answers (use it: on/off) and, when there is none,
lets you connect to an **external** daemon (the Linux `feeddaemon`, HTTP): address (e.g. `http://server:8765`, no TLS built in, so use https
or a VPN/SSH tunnel) and the bearer token from `feeddaemon token create newsboard`; "Test connection" pings it. Saved as
`"feedDaemon": "remote"`, `daemonUrl`, `daemonToken` (clear text, like the API key) and applied at once with OK. Without the
server the board falls back to its own fetching and retries every 5 minutes. Extra test: `common/Windows/feeddaemonclient/tests/test_remote.nim`.
