# EntityMesh

The news as a knowledge graph instead of a list. Entities (organisations, people, places, technologies, laws) are the
nodes, their relations (co-occurrence, cooperation, acquisition, criticism) the edges. A force-directed layout arranges
them, edges fade with a 14-day half-life unless new articles reinforce them, and the window costs 0% CPU once the layout
has settled. Nim + Win32 + Direct2D/DirectWrite, one 1 MB exe that needs nothing but Windows 10+ system DLLs.

    build-release.bat            # entitymesh.exe (gcc, -d:danger, static)
    build-dev.bat                # debug build
    nimble test                  # unit tests (extractor, graph/quadtree/physics, store)

## Where the data comes from

EntityMesh is a feeddaemon client like the other programs (`common/Windows/feeddaemonclient`, `app_id` `entitymesh`,
work dir `%APPDATA%\entitymesh`). `feedbackend.AutoBackend` picks the way at start and switches by itself:

* **Feed-Daemon running**: the app registers, hands over its feed list once (`feeds.json`, copied from EchoChamber's on
  the first start, else a few defaults) and the daemon fetches into `feeds.db`. The worker thread reads the new rows
  and acknowledges them. The status line says so ("Feed daemon active · last fetch ... · 1 feeds · 0 unacknowledged").
* **No daemon** (or `"feedDaemon": "never"` in `settings.json`, or `ENTITYMESH_FEEDDAEMON=never`): the program's own
  feedcore fetch cycle runs ("Built-in fetching"); it pings for the daemon every 5 minutes and hands over when it appears.
* **EchoChamber's `matrix.db`** is read as an additional source (recent `articles`, read only) whenever its folder
  changes; the article id is the same hash, so an article that arrives twice is one row. `ENTITYMESH_MATRIX=<path>`
  points elsewhere (a non-existing path switches the source off).

Everything EntityMesh writes lives in **its own** `%APPDATA%\entitymesh\entitymesh.db` (WAL, `synchronous=NORMAL`,
`foreign_keys=ON`; SQLite is `winsqlite3.dll`); no other program's database is modified. Articles older than 60 days
are deleted when the database is opened, `ON DELETE CASCADE` takes their relations with them.

| table / index | |
|---|---|
| `entities`, `entity_edges` | the schema of the task; one `entity_edges` row per (pair, relation, article) |
| `articles` | the article store the relations refer to (same definition as EchoChamber's) |
| `em_processed(article_id)` | which articles were analysed |
| `em_authored(article_id)` | which articles' bylines were linked (see *Authors*) |
| `em_watch(entity_id, since_row)`, `em_watch_seen` | the watch list and how far its events were looked at |
| `em_merged(name, into_id)`, `em_merge_no(lo, hi)` | merged duplicates (later mentions of the name go to `into_id`) and pairs the user kept apart |
| `em_blocked(entity_id)`, `em_user_type(entity_id)` | entities the user hid ("not an entity") and those whose type the user set |
| `em_meta(key, value)` | `analysis` = the extraction version the relations come from, `rebase_watch` while a new analysis runs |

A worker thread analyses every article once (extraction below) and then sleeps in `WaitForMultipleObjects` until a
command, an own fetch result, a change of the data folder (`FindFirstChangeNotification`) or the next daemon poll
(60 s while the daemon fetches) is due; nothing polls faster than that.

## Using it

| | |
|---|---|
| wheel | zoom around the cursor |
| drag background / drag a node | pan / move the node (it springs back into the layout when released) |
| click a node | select (the view zooms to it and its neighbours): its relations, aliases and the latest headlines open at the right; click a headline to open the article, click a relation to jump to that entity |
| hover | tooltip (also for the small nodes without a label: the pointer may be up to 9 px beside the dot), the neighbourhood is highlighted |
| `1`-`6` or the chips | show/hide ORG, PERSON, LOC, TECH, LAW, AUTHOR (off by default, see *Authors*) |
| `A` or `strongest · rising` over the list | order the list by strength or by how much an entity is rising (see *Rising*) |
| `new n` over the list | only the entities that are new since the window was last closed |
| `W` or the star in the panel | watch the selected entity; the `★` top right opens the list of its news (see *Watch list*) |
| `✦ n` top right | new links: two of the 300 strongest entities named together for the first time in 48 h; a click on one shows the pair as a chain with its article |
| `⇄ n` top right | probable duplicates (see *Duplicates*): `merge` / `no` per pair, also in the panel of a selected entity |
| `change type` / `not an entity` in the panel | correct the type of the selected entity / hide it; a hidden one is offered in the search ("hidden · show again") |
| `Home` / double click | fit the view (ignores the outermost 2 % of the nodes) |
| `N` | how many entities to show: 150, 300, 500, 1000, 2500, **5000**, 10000, 25000 |
| `Ctrl` + wheel | strength of the glass (opacity of the window surface, 0.25 … 1, steps of 0.05) |
| `G` | glass on / off (off = opaque window) |
| `Space` | freeze / continue the layout |
| timeline (bottom of the middle) | drag the ends, the band or a new period over the day bars (articles of the selected entity per day) to set the period of the headlines; chips `24 h` `7 d` `30 d` `All`; double-click = all days |
| `/` | search the entity list (type, `Enter` selects the first hit, `Esc` clears / leaves) |
| `Up` / `Down` / `PgUp` / `PgDn` | walk through the entity list (list view; the selection follows, also while searching) |
| `V` | list + neighbourhood view (the default) / full graph |
| `T` | theme: automatic / light / dark |
| `F1`, `H` or the `?` button | help window (`Esc`, `Enter`, `Backspace` or a click closes it) |
| `K` | topics collapse into one node each when zoomed out (click opens a topic, `Esc` closes it) |
| `D` | show / hide the rest (nodes beyond the simulated core) |
| `L` | label density (cycles) |
| `E` | minimum edge weight (cycles 0.08 / 0.15 / 0.3 / 0.6) |
| `M` | minimum mentions per entity (cycles 1 / 2 / 3 / 5) |
| `R` / `F5` | reload (also happens by itself when the window is activated after 30 min) |
| `Esc` / click on the background | back to the overview: the view you had before the first click comes back |
| `Backspace`, `Alt+Left`, mouse back button, **‹ Zurück** | one step back in the history of selections (the view of that moment glides back); the breadcrumb row under the button (`Berlin › AfD › CDU`) jumps to any earlier entity |

Colours: node = type, a halo = among the most mentioned in the last 48 h (mention velocity), an amber ring = new since
the window was last closed (around a neighbour: the relation is new), line colour = relation (grey co-occurrence, green
cooperation, orange acquisition, red criticism, blue-grey writes about; verb relations carry an arrow from actor to
target). Node size grows with the logarithm of the mention count. The layout of the last session is stored in
`%APPDATA%\entitymesh\entitymesh.layout` and shown immediately on the next start.

**Bridge search.** Select an entity, then `Ctrl`+click a second one: the strongest short chain of relations between them
(`common/src/entitymesh/pathfinding.nim`, Dijkstra on the snapshot graph; every link costs 1 to 3 depending on its decayed
weight, so fewer hops win and stronger links break ties; hubs with > 200 relations cost extra; at most 8 hops, hidden
types are not crossed) lights up and everything else drops to 15 %. For a few seconds a light pulse runs from the first
to the last entity. The panel shows one card per hop with the newest article that mentions both entities (and how many
more there are); a click on a card opens it. `Esc` or a click on the background leaves the chain (the selection stays),
the next `Esc` is the usual one. The search runs on the UI thread when you click: ~1 ms for 5k entities, ~10 ms (rarely
30 ms) for 25k; nothing runs while idle.

**New since last time.** Closing the window stores the time in `settings.json` (`seenUntil`). On the next start an
entity first seen after it gets an amber ring (list, full graph), an edge whose oldest article is younger than it marks its
neighbour in the neighbourhood view, and `new n` over the list narrows the list to these entities. The edge's age comes
from the edge cache (`EdgeInfo.first`), no extra query.

**News tickers.** A live blog, news ticker or digest names many unrelated things side by side ("News: Ukraine talks, US
President Trump, AfD data leak"). `extract.tickerFactor` recognises them by the title ("News:", "Liveblog", "– live",
"Liveticker", "Morning Briefing", "what we know so far" ...) or by naming 12 or more entities, and their relation rows
are stored with a quarter of the weight. On the real database this took 22 % of the total relation weight away.

**Corrections.** `change type` in the panel shows the type chips; the choice is kept in `entities` and in
`em_user_type`, so later mentions and a new analysis keep it, and an AI verdict on the type no longer applies.
`not an entity` hides the entity (`em_blocked`): it leaves every snapshot, nothing is deleted, and a search for its name
lists it with "hidden · show again".

**New analysis.** When the extraction changes, `store.AnalysisVersion` goes up; on the next start all relation rows are
built again from the articles (`em_meta`). Entities stay, and with them merges, stars, hidden ones and the user's types;
mention counts are counted anew and every other type is decided again by the entity's next mention in the new analysis
(not by a merged-away name or a lone surname). The secondary indexes of `entity_edges` are dropped for it and built
again at the end, the batches are 2 000 articles, and the watch list does not report the rebuilt rows. Measured on the
real database (19 000 articles, release build): ~35 s on the worker thread (with the indexes and batches of 250 it was
past two minutes: each commit rewrote most index pages). Version 2 (2026-10-21) brought the ticker weight, "New York
Knicks" / "New England Patriots" (a leading "New" before a place stays), "Premier League" (a title word before an
organisation word stays: no "League" person) and sports words as organisation words.

**Kept between sessions.** The type chips, the relation chips and the list order are written to `settings.json`
(`types`, `relations`, `listOrder`) whenever they change and come back on the next start; with the AUTHOR chip on, the
first snapshot already holds the authors.

**Media spectrum.** The panel of a selected entity shows under its relations which outlets report on it: one stacked
bar of its articles per publisher domain (the six biggest, the rest grey) and the biggest names with their counts
(`store.sourcesOf`, asked for with the headlines).

**New links** (`✦`). `hints.novelLinks` looks, on the UI thread when a snapshot arrives, for edges between two of the
300 strongest nodes whose oldest article (`EdgeInfo.first`) is younger than 48 h, bylines left out, strongest pair
first. "For the first time" means within what the database keeps (articles of the last 60 days). News tickers that name
many topics in one article produce such links, too.

**Duplicates** (`⇄`). `hints.mergeHints` runs on the worker with every snapshot (~60 ms at 5 000 nodes) over the 3 000
strongest nodes: the same name spelt differently (`normKey`: folded, w/v, z/s, k/c, j/y, ph/f, doubled letters single;
"Wladimir Putin" / "Vladimir Putin", "Selenskyj" / "Zelenskyy"), sharing a neighbour; a lone surname and the one person
it belongs to ("Trump" -> "Donald Trump"; the person's name has to start with a known first name, so "Champions League"
is no person here; most shared neighbours, at least 2 and twice the runner-up); an -s form and its base ("Houthis" ->
"Houthi"). `merge` moves the relation rows, mentions, first/last seen, the star and the name (as an alias) to the kept
entity and deletes the other (`store.mergeEntities`); `em_merged` sends the name to the kept entity in later articles.
Merging cannot be undone. `no` stores the pair in `em_merge_no` and it is not suggested again. The hints stay
suggestions: "Black" -> "Wayne County Black" passes the rules.

**Rising** (`A`). Per entity the raw relation weight of the last 48 h is compared with an average 48 h of the 14 days
before: `rise = (heat + 3) / (base + 3)` (`store.riseOf`; the 3 keeps a name out of nowhere from topping the list with a
single article, below a 48 h weight of 2 there is no rise). The list then shows the entities with a rise of 1.5 or more,
steepest first, with the factor (`×4.3`) instead of the mention bar; the tooltip says "rising ×4.3". The window of rows
the edge cache keeps for this is 16 days (was 48 h for the halo).

**Watch list** (`W`). A starred entity is kept in `em_watch` with the highest relation row at that moment. Whenever the
worker builds a snapshot anyway (new articles, reload, the hourly decay) it also reads the typed relations (cooperation,
acquisition, criticism) of the watched entities that came in after their star; nothing polls for them. A new one shows
as `★ n` top right, its sentence goes into the status line and the taskbar button flashes while the window is in the
background (`FlashWindowEx`). A click on the star lists the newest ten (a click opens the article); opening the list
marks them as seen (`em_watch_seen`).

**Authors** (`6`). The byline of an article (`dc:creator` / `author` of the feed, `feeds.db`'s `author` column in daemon
mode) is kept in `articles.author`. `byline.nim` splits it into people (`,` `;` `&` `and` `und`; agencies such as dpa,
Reuters, desks, e-mail addresses and anything longer than four words are dropped), and `store.analyzeAuthors` links each
person to the at most five entities with the most relation weight in the article (`WRITES_ABOUT`, weight 0.3, author ->
topic). Authors are entities of type `AUTHOR` whose `canonical_name` carries the prefix `✍ ` so that a journalist and a
PERSON of the same name stay apart; the UI shows the name without it. They are only put into the snapshot while the
`6` chip is on (`ckAuthors`), so hidden they take no slot, no part in the layout and no AI rating; clustering ignores
`WRITES_ABOUT` edges. At start the worker copies the bylines of older articles from `feeds.db` (read only) and links
them. EchoChamber's `matrix.db` has no bylines.

**Topic clusters** (`C` switches them off/on). The worker groups the entities by label propagation
(`common/src/entitymesh/clustering.nim`) whenever it builds a snapshot, i.e. on new articles, reload and the hourly
decay; nothing runs while the window idles. A cluster has at least 3 entities, 25k nodes take ~0.1 s on the worker
thread. Each cluster gets a colour (leading entity's id mod 12), a soft bubble behind the graph (convex hull of its
nodes), a coloured rim on its nodes, and its plain co-occurrence edges are tinted; edges between clusters stay grey.
Selecting a node or clicking a bubble dims the other clusters (`Esc` leaves the focus); hovering a bubble shows the
three strongest entities of the topic.

The window is frosted glass like Newsboard's: DirectComposition surface (`wingpu`), the DWM blurs the desktop behind it
(`glass.nim`, blur-behind, not acrylic) and Direct2D paints the tint. Strength and on/off are kept in `settings.json`
(`glass`, `glassAlpha`). Needs "Transparency effects" in Windows; without them (or over Remote Desktop) it stays a
translucent tint. The side panel and tooltips are nearly opaque so they stay readable at any strength.

Environment: `ENTITYMESH_DATA` (other data folder), `ENTITYMESH_DB` (other database file), `ENTITYMESH_MATRIX`, `ENTITYMESH_FEEDDAEMON=never`, `ENTITYMESH_MAX_NODES` (default 5000),
`ENTITYMESH_MIN_MENTIONS` (default 2: an entity seen once is noise), `ENTITYMESH_TRACE=1` (startup stages and
frame-time breakdown to `%TEMP%\entitymesh_trace.txt`).

## The maths

* **Decay.** `W_eff(t) = W_base * exp(-lambda (t - t_event))`, `lambda = ln 2 / 14 d`, per relation row (its `t_event`
  is the article date). Edges below `theta = 0.08` are neither simulated nor drawn. Because exponential decay composes,
  the UI keeps the weights as of the snapshot and scales them with the age of the snapshot: edges fade while the window
  stays open without a reload.
* **Layout.** Fruchterman-Reingold forces, `k = C sqrt(Area / |V|)`: repulsion `k^2/d` between all pairs (Barnes-Hut
  over a quadtree, theta 0.9, cut off at 8k so separate components do not push each other out of sight), attraction
  `d^2/k * W` along live edges (`W` = `W_eff` mapped to 0.4..1), weak gravity. Damped velocity integration with a
  cooling temperature (the step limit shrinks by 1 % per tick); the layout sleeps when the temperature has cooled
  down or the kinetic energy has stayed low. A drag or a new snapshot reheats only as much as needed (nodes that were
  there keep their position, new ones start next to a neighbour).
* **QuadTree** (`quadtree.nim`): one pool, rebuilt each tick bottom-up (Morton sort + prefix sums: 25k nodes 15 -> 5 ms), serves both the repulsion and the hover/click test.

## Performance for large graphs

Measured on a synthetic database (24 662 nodes, 99 038 edges, 4 cores).

* **Parallel repulsion** (`parrepulse.nim`): from 2000 nodes on, the Barnes-Hut repulsion is split into chunks of 256 nodes and worked off by a pool of (cores - 1) sleeping threads plus the caller. The result is bit-identical to the serial loop. Tick 64 -> 28 ms. `EM_THREADS=n` limits the threads in `../common/tests/bench_tick.nim`.
* **Bottom-up quadtree** (`quadtree.nim`): built from a Morton-code sort (radix sort) and prefix sums instead of inserting point by point. Build time 15 -> 5 ms; the cells are the same as before.
* **Simulated core + satellites**: only the strongest `ENTITYMESH_SIM_NODES` nodes (default 3000) are simulated. The snapshot is sorted by rank, so they are a prefix of the node arrays. All other nodes hang on their strongest simulated neighbour at a fixed offset and move with it. Tick for 24 662 nodes: 28 -> 2.8 ms.
  * Satellites fade in between zoom 0.9 and 1.2 (`RevealZoom`), with a label budget of their own so that they appear one after the other.
  * A selected satellite and the neighbourhood of the focus are shown at any zoom (selecting one zooms out to its relations).
  * Hover and click work on visible satellites.
* **Incremental snapshots** (`store.loadSnapshot`): the relation rows are append-only, so the per-pair sums are cached (`EdgeCache`), decayed to the new time, and only rows added since the last call are read. Entities live in dense slots (arrays instead of hash tables), the 48 h heat comes from a cached window of recent rows, names are read only for the nodes that make the cut. The cache is rebuilt every 30 min or when the row count does not match. Snapshot ~0.9 s -> ~0.09 s (the first one stays at ~0.7 s).
* **Throttled progress snapshots** (`worker.publishSoon`): snapshots that only report progress (every ~1000 articles of a backlog, after each AI batch) are skipped while the last one is younger than max(2 s, 5x its build time) and posted at the next quiet moment. Final snapshots are never delayed.

## View and limits

* The first view and `Home` frame the 400 strongest nodes (`FitNodes`); all 25k would shrink the hubs to specks. The periphery is a zoom-out away.
* The header shows the zoom level and, while a graph is cut, "simulating the strongest N of M".
* `ENTITYMESH_MAX_NODES` defaults to 5000 (was 500); the `N` key steps up to 25000.
* Hover and selection survive a new snapshot (they are kept by entity id).
* Per-frame allocations in `drawGraph` are gone (`near`, `placed`, `toDraw` are reused; label texts are clipped once).

## Tests and tools

* `../common/tests/test_graph.nim`: threaded vs. serial layout identical, bottom-up tree finds every point (also coincident ones), satellites ride along with their anchor.
* `../common/tests/test_store.nim`: incremental snapshots equal one built from scratch.
* `../common/tests/bench_tick.nim`: `EM_THREADS`, `EM_SIM`, an incremental `loadSnapshot` timing and the extent of the strongest nodes.
* `.gitattributes` keeps `*.nim`, `*.md` etc. at CRLF.

## Entity extraction (`extract.nim`, `gazetteer.nim`)

Rule based, English and German, no models. Capitalised runs are classified by: alias tables (countries, cities, states,
institutions, companies, laws; acronyms match only in capitals so `WHO` is the organisation and `who` is not), legal
forms (`AG`, `Inc.` ... are stripped from the canonical name), organisation/law/place words, first names and titles
(`Chancellor Olaf Scholz` -> `Olaf Scholz`, PERSON), speech verbs next to a name. A lone surname ("Scholz", "Trump") is
resolved to the full name of the same article and, across articles, to the one known person with that surname. Because
German capitalises every noun, a bare capital is not enough there: unlisted guesses need a second mention. Title-case
headlines and all-caps banners are recognised and not mistaken for names.

Relations per sentence: two entities in one sentence are linked (weight 1.0 headline, 0.6 body); when a trigger verb
stands directly between them (`acquires`, `übernimmt`, `partners with`, `kooperiert`, `criticizes`, `kritisiert` ...)
the relation is typed and directed (passive "acquired by" is turned around, weight 1.5 / 1.0); the main entities of an
article are additionally linked faintly (0.2). Per article at most 14 entities.

Limits to know about: types of unlisted names are guesses (two capitalised English words -> PERSON, otherwise ORG),
sports teams come out as ORG, German genitives (`Trumps`) are separate entities, and only the teaser/summary
EchoChamber stores is analysed when an article has no body. `../common/tests/inspect_db.nim <copy of matrix.db>` prints what
comes out for a real database, `../common/tests/tune_layout.nim` the layout quality numbers.

## Measured (this machine: Windows 10, three GPU drivers, session over Remote Desktop)

| | target | measured |
|---|---|---|
| first paint | < 100 ms | 240-300 ms (window ~40, app init ~15, D3D11 / Direct2D / DirectComposition set-up ~95, first frame ~100; the graph follows ~300 ms later: the worker builds the first snapshot in 250-350 ms, shown at once with the stored layout) |
| idle CPU, layout settled | 0.0 % | 0.016 s over 30 s (one scheduler tick) |
| memory, 500 entities / 212-node real database | < 20 MB | 33 MB private; working set trims to 13-15 MB when the layout sleeps (the D3D11 + Direct2D + DirectComposition runtime is most of it) |
| memory, 25 000 entities / 100 000 edge rows | < 20 MB | 55 MB private (`../common/tests/make_stress_db.nim`) |
| frame (draw + physics) at 500 nodes | 60+ fps | 4-8 ms of work; frames are paced by the display (this session: 32 Hz remote adapter) |
| 5 000 nodes, 15 000 edges | | 8 ms per physics tick |
| 25 000 nodes | | ~23 ms to draw (strongest 3 000 nodes / 3 500 edges), the layout needs ~40 s to settle |
| analysis | | 744 real articles in 0.4 s |
| real database, 5 000 of 22 570 entities, 24 700 edges | | 5-9 ms of work per frame in every view (physics tick ~3 ms); snapshot hand-over on the UI thread ~25 ms; worker builds a snapshot in 250-350 ms |
| real database 2026-10-21 (19 000 articles, 25 000 entities), 5 000 nodes, debug build | | first snapshot 1.35 s before the rise window, 1.45-1.65 s with it (the 16-day row window of the edge cache); incremental snapshots ~250 ms; idle 0-0.016 s CPU over 30 s |
| real database, `ENTITYMESH_MIN_MENTIONS=1`: 21 000 entities, 64 400 edges | | topic overview ~13 ms of work per frame (24 ms before the text layout cache), full graph 4-8 ms; snapshot hand-over ~20 ms (130 ms before the one-pass `foldName`); worker 550-800 ms per snapshot |

`ENTITYMESH_TRACE=1` writes these numbers: per 60 frames the average of each part of a frame (`present` is the wait for
the display, not work), the physics tick, and per snapshot what the worker spent on loading, the backlog check and the
topics.

The memory and start-up targets of the task are not reachable with Direct2D on this machine (see the table); the
default of 5000 entities keeps everything interactive, `N` and `ENTITYMESH_MAX_NODES` go up to 25 000.

## Layout of the code

The program is split three ways: `../common` holds everything both ports share, `Windows/src` only what is Windows
specific (the Linux port is in `../Linux`). The shared application (`app.nim`) draws through `entitymesh/gfx` and talks
to the window through `entitymesh/platform`; both exist once per platform.

    ../common/src/entitymesh/app.nim        view, selection, history, painting, input handling (no window code)
    ../common/src/entitymesh/worker.nim     worker thread: feed backend (daemon / own fetch), database, analysis, snapshots, commands
    ../common/src/entitymesh/config.nim     data folder, feeds.json, settings.json
    ../common/src/entitymesh/store.nim      schema, incremental analysis, decayed snapshot, headlines
    ../common/src/entitymesh/extract.nim    tokenizer, entity classification, relations
    ../common/src/entitymesh/gazetteer.nim  word lists and alias tables
    ../common/src/entitymesh/byline.nim     feed bylines -> people (the AUTHOR layer)
    ../common/src/entitymesh/hints.nim      new links between big entities, probable duplicates (pure)
    ../common/src/entitymesh/nav.nim        selection history (back / breadcrumbs), pure logic
    ../common/src/entitymesh/graph.nim      graph in memory, force-directed layout, picking, layout persistence
    ../common/src/entitymesh/quadtree.nim   Barnes-Hut quadtree
    ../common/src/entitymesh/parrepulse.nim threaded repulsion
    ../common/src/entitymesh/model.nim      shared types, decay
    ../common/src/entitymesh/uitypes.nim    Color, Box, FontId, Key (the vocabulary of app / gfx / platform)
    ../common/src/entitymesh/aiclient.nim, airate.nim, aitest.nim   the optional LLM rating
    ../common/src/entitymesh/trace.nim      ENTITYMESH_TRACE
    ../common/tests/                        unit tests and developer tools (`nimble test`)

    src/entitymesh.nim            Win32 window: message loop, input -> app*, DPI, dark title bar
    src/entitymesh/platform.nim   UI-thread messages, timers, worker wake-up, folder watch (the Windows half of the interface)
    src/entitymesh/gfx.nim        Direct2D / DirectWrite primitives on the wingpu swapchain (the Windows half of gfx)
    src/entitymesh/settingsdlg.nim  the AI settings dialog (native controls)
    src/entitymesh/secret.nim     DPAPI for the API key
    (SQLite binding: ../../common/sqlite, winsqlite3.dll)
    src/entitymesh/glass.nim      blur-behind switch (copy of Newsboard's)
    src/entitymesh/d2d.nim        Direct2D / DirectWrite vtable bindings (winim has none; copy of EchoChamber's)
