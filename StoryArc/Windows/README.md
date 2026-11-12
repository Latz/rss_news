# StoryArc

A timeline of the news in which articles that belong together are grouped into **stories** and drawn as a thread with
branches and turning points. Instead of a flat list of headlines you see how a topic develops over days and weeks:
what came first, what follows from what, and where the story took a new direction. Nim + Win32 + Direct2D/DirectWrite,
no CPU use while idle (message-driven; the animation timer only runs while something moves).

    nim c -d:release src/storyarc.nim        # storyarc.exe (GUI app, -d:useMalloc, see src/storyarc.nim.cfg)
    nim c -r tests/test_daemon.nim           # feeddaemon integration test (build feeddaemon.exe first)
    nim c -r tests/test_remote.nim           # external daemon: settings, HTTP transport, pulled articles (no network)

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

## Stream view and chronicle

* **Stream view** (`V`, or the "view: ..." label in the header): the timeline turns into a streamgraph. Every one of the 36 biggest
  stories is a band whose thickness is its article rate (6 hour buckets, smoothed); the bands are stacked around a centre line,
  ordered by the time of their thickest part. Time zoom and pan work as in the timeline. Hover shows title, size and span, a click
  selects the story (the others fade), a double-click returns to the timeline on that story. Bands that are thick enough carry
  their title.
* **Chronicle** (`C`): while a story is selected, a panel on the right lists its articles in order: time, source, headline, turning
  points as stars. Hovering an entry highlights its dot in the timeline, a click opens the article, the wheel scrolls the panel.

## NEW and HOT

The tag in the story column counts the articles of a story that were published in the **last 24 hours**:

| tag | colour | condition |
|---|---|---|
| `NEW` | amber | 1 or 2 articles in the last 24 hours: the story has just got something new |
| `HOT` | red | 3 or more articles in the last 24 hours: the story is moving fast right now |
| none | | no article in the last 24 hours |

`HOT` replaces `NEW` (a story never shows both). The same 24-hour window draws the faint halo around the newest dots in the
timeline. The tag depends only on the age of the articles, not on the story's size: a big old story has no tag.

## What the colours mean

| element | colour | meaning |
|---|---|---|
| dot (fill), curves, band, bar on the left edge, mini bar chart | one hue per story | identifies the story; picked from the story's index (golden-angle steps around the colour wheel), so neighbouring stories differ clearly. Stable while the list stays the same, but not tied to a topic – it can change when stories are added or re-clustered |
| ring around a dot, small dots in the story column | one of 7 hues per source | the feed's host (blue, violet, green, yellow, pink, periwinkle, lime); the same host always gets the same colour, different hosts may share one. Grey = source unknown |
| faint halo around a dot | story colour, transparent | article from the last 24 hours |
| glowing four-pointed star | amber | turning point (article with a lot of new information) |
| `NEW` tag | amber | the story has an article from the last 24 hours |
| `HOT` tag | red | three or more articles in the last 24 hours |
| thin vertical line on the time axis | amber, transparent | now |
| band behind a story | story colour, fading to the right | lifetime of the story, strongest at the start; selected stories are brighter |

The size of a dot (not its colour) shows the novelty of the article; see above.

## Removing a feed

Menu → Settings → *Remove feed...* lists all feeds with their article counts; select one and press *Remove* (Enter / double-click).
The feed is deleted from `feeds.txt` and StoryArc unsubscribes it at the feed daemon. That cancels only StoryArc's own subscription: the
daemon keeps fetching the feed as long as another program is subscribed to it, and drops it only when nobody is left. Articles that
are already loaded stay in the timeline; they just lose their source ring colour.

## Controls

| input | action |
|---|---|
| mouse wheel over the timeline | zoom in time (around the cursor) |
| drag | pan |
| mouse wheel over the story column, or Shift + wheel | scroll vertically |
| click a story / a dot | select (expand) the story; Esc deselects |
| double-click a dot | open the article in the default browser |
| `S` | show / hide single-article "stories" |
| `V`, click on "view: ..." in the header | toggle timeline / stream view (remembered) |
| `C` | show / hide the chronicle panel of the selected story (remembered) |
| `O`, click on "sort: ..." in the header | toggle sorting: by recency / by story size (remembered) |
| `Home` | fit the whole time range into the window |
| `G` | frosted glass on / off |
| Ctrl + wheel | glass opacity (0.25 .. 1, steps of 0.05; switches the glass on) |
| `F5` | refresh feeds now |
| hamburger button (top right) | menu: **Settings** (frosted glass, show unclustered, sort by size, remove a feed, edit `feeds.txt`, open data folder), **Statistics** (articles, stories, turning points; the *More...* button opens extended statistics: time windows, biggest stories and every feed with its article count and newest article), **About**, **Exit** |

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

StoryArc is a feeddaemon client like the other programs in this repository (`app_id` `storyarc`). Menu → Settings →
**Feed source...** chooses the way; it takes effect at once (the link restarts, no program restart):

* **Local feeddaemon** (default): when the daemon runs, StoryArc hands over its feed list, the daemon fetches into
  `feeds.db`, StoryArc merges the new rows (duplicates by link are dropped) and acknowledges them once they are saved
  in `articles.tsv`. Feeds the daemon knows are adopted. Without a running daemon StoryArc fetches by itself.
* **External feeddaemon** (e.g. on a Linux server): address and token; the articles are pulled over HTTP
  (`POST <address>/rpc`, bearer token) and acknowledged the same way. "Test connection" pings the daemon;
  "Request access" asks it for a token: the window shows a code, you allow it on the server (feeddaemonctl or
  `feeddaemon pair allow <code>`) and the token is filled in. "Accept an untrusted certificate" is for a self-signed
  TLS certificate. When the daemon cannot be reached StoryArc fetches by itself until it answers again.
* **Own fetching**, also the older line `# feedDaemon=never` in `feeds.txt`: StoryArc fetches by itself with feedcore's fetcher
  (worker pool, WinHTTP with system TLS/proxy, gzip/deflate/brotli, conditional GET: an unchanged feed answers 304).
  Feeds that fail are named in the status line ("2 feeds failed (...)"). It fetches on start and on `F5`.

## Files (next to the exe, or in `%STORYARC_DIR%` if set)

| file | content |
|---|---|
| `feeds.txt` | one feed URL per line, `#` comments; created with six defaults (BBC, NPR, Tagesschau, heise, Ars Technica, The Verge) |
| `feedstate.json` | per-feed ETag/Last-Modified and backoff state of the own fetching |
| `articles.tsv` | article cache, `ts \t feed \t link \t title \t snippet`, the newest 20 000 are kept |
| `settings.txt` | `glass=on|off`, `glassAlpha=0.72`, `sort=recency|size`, `view=time|stream`, `panel=on|off` (written by `G` / Ctrl+wheel / the toggles); `feedDaemon=auto|never|remote`, `daemonUrl`, `daemonToken` (encrypted for the Windows user with DPAPI, `dpapi:...`; from another user or PC it must be entered again), `daemonInsecure=0|1` (written by "Feed source") |
| `feeds.db` | the feeddaemon's database (daemon mode only) |

## Source layout

| file | |
|---|---|
| `src/storyarc.nim` | window, layout, interaction, rendering |
| `src/cluster.nim` | story clustering, causal parents, turning points, branch rows |
| `src/stream.nim` | streamgraph data: 6 h buckets, smoothing, stacking of the bands |
| `src/gfx.nim` | Direct2D/DirectWrite wrapper (alpha render target for the glass) |
| `src/glass.nim` | blur-behind (`SetWindowCompositionAttribute`) and dark title bar, same module as in the other programs |
| `src/model.nim` | `Article` / `Story` types |
| `src/store.nim` | `feeds.txt` and `articles.tsv` persistence |
| `src/ownfetch.nim`, `src/rss.nim` | built-in fetching (feedcore fetcher) and item conversion |
| `src/daemonfeed.nim` | feeddaemon rows (local `feeds.db` or pulled from an external daemon) → articles, HTTP transport for the external daemon |
| `src/daemondlg.nim` | "Feed source" window: own fetching / local / external daemon, test connection, request access |
| `src/clusterjob.nim` | clustering on a worker thread (the window keeps drawing), keeps the newest 20 000 articles |
| `src/saver.nim` | `articles.tsv` written on a background thread; daemon deliveries are acknowledged after the write |
| `src/bench.nim` | clustering benchmark |
