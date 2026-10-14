# StoryArc

A timeline of the news in which articles that belong together are grouped into **stories** and drawn as a thread with
branches and turning points. Instead of a flat list of headlines you see how a topic develops over days and weeks:
what came first, what follows from what, and where the story took a new direction. Nim + Win32 + Direct2D/DirectWrite,
no CPU use while idle (message-driven; the animation timer only runs while something moves).

    nim c -d:release src/storyarc.nim        # storyarc.exe (GUI app, -d:useMalloc, see src/storyarc.nim.cfg)
    nim c -r tests/test_daemon.nim           # feeddaemon integration test (build feeddaemon.exe first)

## What you see

The window is frosted glass like the other programs of this repository: the DWM blurs the desktop behind a translucent
tint, panels are white glass on it. Without the glass (`G`, or transparency effects switched off in Windows) it is an
opaque dark window.

* **Left column**: one row per story with its title, a small bar chart of when its articles appeared, "n art. · span · age",
  one dot per source (up to five) and a `NEW` / `HOT` tag (an article within the last 24 hours / three or more).
* **Right area**: the time axis. Each story is a horizontal band that fades towards its latest article; every article is a
  dot at its publication time. The dot size shows how much new information the article brings, the ring around it
  the source (a colour per host), a faint halo marks articles of the last 24 hours. Dots are joined by curves to their
  *causal parent* (the most similar earlier article of the same story), so a story looks like a tree growing to the right.
  Parallel lines of reporting end up on separate branch rows (up to 7 per story).
* **Turning points** are drawn as a glowing four-pointed star: articles that bring a lot of new information relative to
  the story so far.
* The headline of a story's latest article is written next to its last dot. Selecting a story expands it (animated) and
  labels all its articles; hovering a dot shows title, source, date and snippet.

## Controls

| input | action |
|---|---|
| mouse wheel over the timeline | zoom in time (around the cursor) |
| drag | pan |
| mouse wheel over the story column, or Shift + wheel | scroll vertically |
| click a story / a dot | select (expand) the story; Esc deselects |
| double-click a dot | open the article in the default browser |
| `S` | show / hide single-article "stories" |
| `O` | toggle sorting: by recency / by story size |
| `Home` | fit the whole time range into the window |
| `G` | frosted glass on / off |
| Ctrl + wheel | glass opacity (0.25 .. 1, steps of 0.05; switches the glass on) |
| `F5` | refresh feeds now |

## How the clustering works

Fully offline and deterministic; the whole list is re-clustered whenever new articles arrive (a few ms for 10 000
articles). No models, no network calls (`src/cluster.nim`):

1. Title + snippet are tokenized (English and German stop words, crude suffix stripping) and terms are interned.
2. Terms get an idf weight; terms that are everywhere or occur only once get weight 0.
3. Articles are processed chronologically. An article joins the story whose accumulated term profile covers the
   largest idf-weighted share of the article (via an inverted index) if that share is at least 0.42 and at least two
   terms match; otherwise it opens a new story. A story that has been silent for 21 days is not extended.
4. Inside a story every article gets its most similar recent article as causal parent, a novelty score
   (`1 - coverage`, ≥ 0.5 marks a turning point) and a branch row.

## Where the data comes from

StoryArc is a feeddaemon client like the other programs in this repository (`app_id` `storyarc`). `feedlink` picks
the way at start and switches by itself:

* **Feed daemon running**: StoryArc hands over its feed list, the daemon fetches into `feeds.db`, StoryArc merges
  the new rows (duplicates by link are dropped) and acknowledges them. Feeds the daemon knows are adopted.
* **No daemon**, or the line `# feedDaemon=never` in `feeds.txt`: StoryArc fetches by itself with feedcore's fetcher
  (worker pool, WinHTTP with system TLS/proxy, gzip/deflate/brotli, conditional GET: an unchanged feed answers 304).
  Feeds that fail are named in the status line ("2 feeds failed (...)"). It fetches on start and on `F5`.

## Files (next to the exe, or in `%STORYARC_DIR%` if set)

| file | content |
|---|---|
| `feeds.txt` | one feed URL per line, `#` comments; created with six defaults (BBC, NPR, Tagesschau, heise, Ars Technica, The Verge) |
| `feedstate.json` | per-feed ETag/Last-Modified and backoff state of the own fetching |
| `articles.tsv` | article cache, `ts \t feed \t link \t title \t snippet`, the newest 20 000 are kept |
| `settings.txt` | `glass=on|off`, `glassAlpha=0.72` (written by `G` / Ctrl+wheel) |
| `feeds.db` | the feeddaemon's database (daemon mode only) |

## Source layout

| file | |
|---|---|
| `src/storyarc.nim` | window, layout, interaction, rendering |
| `src/cluster.nim` | story clustering, causal parents, turning points, branch rows |
| `src/gfx.nim` | Direct2D/DirectWrite wrapper (alpha render target for the glass) |
| `src/glass.nim` | blur-behind (`SetWindowCompositionAttribute`) and dark title bar, same module as in the other programs |
| `src/model.nim` | `Article` / `Story` types |
| `src/store.nim` | `feeds.txt` and `articles.tsv` persistence |
| `src/ownfetch.nim`, `src/rss.nim` | built-in fetching (feedcore fetcher) and item conversion |
| `src/daemonfeed.nim` | feeddaemon `feeds.db` rows → articles |
| `src/bench.nim` | clustering benchmark |
