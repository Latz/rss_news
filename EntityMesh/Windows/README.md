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
| `1`-`5` or the chips | show/hide ORG, PERSON, LOC, TECH, LAW |
| `F` / double click | fit the view (ignores the outermost 2 % of the nodes) |
| `N` | how many entities to show: 150, 300, **500**, 1000, 2500, 10000 |
| `Ctrl` + wheel | strength of the glass (opacity of the window surface, 0.25 … 1, steps of 0.05) |
| `G` | glass on / off (off = opaque window) |
| `Space` | freeze / continue the layout |
| `R` / `F5` | reload (also happens by itself when the window is activated after 30 min) |
| `Esc` / click on the background | back to the overview: the view you had before the first click comes back |
| `Backspace`, `Alt+Left`, mouse back button, **‹ Zurück** | one step back in the history of selections (the view of that moment glides back); the breadcrumb row under the button (`Berlin › AfD › CDU`) jumps to any earlier entity |

Colours: node = type, a halo = among the most mentioned in the last 48 h (mention velocity), line colour = relation
(grey co-occurrence, green cooperation, orange acquisition, red criticism; verb relations carry an arrow from actor to
target). Node size grows with the logarithm of the mention count. The layout of the last session is stored in
`%APPDATA%\entitymesh\entitymesh.layout` and shown immediately on the next start.

The window is frosted glass like Newsboard's: DirectComposition surface (`wingpu`), the DWM blurs the desktop behind it
(`glass.nim`, blur-behind, not acrylic) and Direct2D paints the tint. Strength and on/off are kept in `settings.json`
(`glass`, `glassAlpha`). Needs "Transparency effects" in Windows; without them (or over Remote Desktop) it stays a
translucent tint. The side panel and tooltips are nearly opaque so they stay readable at any strength.

Environment: `ENTITYMESH_DATA` (other data folder), `ENTITYMESH_DB` (other database file), `ENTITYMESH_MATRIX`, `ENTITYMESH_FEEDDAEMON=never`, `ENTITYMESH_MAX_NODES` (default 500),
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
* **Parallel repulsion** (`parrepulse.nim`): from 2000 nodes on, the repulsion loop is split into chunks of 256 nodes and worked off by a pool of (cores - 1) sleeping threads plus the caller. The result is bit-identical to the serial loop. Measured on 4 cores, 25k nodes: tick 64 -> 28 ms (the rest - tree build, edges, integration - is serial). `EM_THREADS=n` limits the threads in `tests/bench_tick.nim`.
* **Satellites**: only the strongest `ENTITYMESH_SIM_NODES` (default 3000) nodes are simulated. The rest (snapshot order = rank) hangs on its strongest simulated neighbour at a fixed offset, is not simulated and fades in between zoom 0.9 and 1.2. Default `ENTITYMESH_MAX_NODES` is 5000; the N key goes up to 25000. 25k nodes: tick 28 -> 2.8 ms (`EM_SIM=n` in `bench_tick`).
* **Incremental snapshot** (`store.loadSnapshot`): the relation rows are append-only, so their per-pair sums are kept in an `EdgeCache`, decayed to the new time, and only rows added since the last call are read (full rescan every 30 min or when the row count does not match). Names are read only for the nodes that make the cut. Pairs and entities live in dense slots (arrays instead of hash tables), the 48 h heat comes from a cached window of recent rows, the edge list needs no sort. 25k nodes: ~0.9 s -> ~0.09 s per snapshot (first one ~0.7 s).
* **Throttled progress snapshots** (`worker.publishSoon`): snapshots that only report progress (every ~1000 articles of a backlog, after each AI batch) are skipped while the last one is younger than max(2 s, 5x its build time) and posted at the next quiet moment (`flushPublish`). Final snapshots (end of analysis, commands) are never delayed.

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
EchoChamber stores is analysed when an article has no body. `tests/inspect_db.nim <copy of matrix.db>` prints what
comes out for a real database, `tests/tune_layout.nim` the layout quality numbers.

## Measured (this machine: Windows 10, three GPU drivers, session over Remote Desktop)

| | target | measured |
|---|---|---|
| first paint | < 100 ms | 300-370 ms (process start ~70, D3D11 / Direct2D / DirectComposition set-up ~200; the graph follows ~1 ms later, shown at once with the stored layout) |
| idle CPU, layout settled | 0.0 % | 0.016 s over 30 s (one scheduler tick) |
| memory, 500 entities / 212-node real database | < 20 MB | 33 MB private; working set trims to 13-15 MB when the layout sleeps (the D3D11 + Direct2D + DirectComposition runtime is most of it) |
| memory, 25 000 entities / 100 000 edge rows | < 20 MB | 55 MB private (`tests/make_stress_db.nim`) |
| frame (draw + physics) at 500 nodes | 60+ fps | 4-8 ms of work; frames are paced by the display (this session: 32 Hz remote adapter) |
| 5 000 nodes, 15 000 edges | | 8 ms per physics tick |
| 25 000 nodes | | ~23 ms to draw (strongest 3 000 nodes / 3 500 edges), the layout needs ~40 s to settle |
| analysis | | 744 real articles in 0.4 s |

The memory and start-up targets of the task are not reachable with Direct2D on this machine (see the table); the
default of 500 entities keeps everything interactive, `N` and `ENTITYMESH_MAX_NODES` go up to 25 000.

## Layout of the code

    src/entitymesh.nim            window, input, painting (Direct2D), view
    src/entitymesh/worker.nim     worker thread: feed backend (daemon / own fetch), database, analysis, snapshots, commands
    src/entitymesh/config.nim     data folder, feeds.json, settings.json
    src/entitymesh/store.nim      schema, incremental analysis, decayed snapshot, headlines
    src/entitymesh/extract.nim    tokenizer, entity classification, relations
    src/entitymesh/gazetteer.nim  word lists and alias tables
    src/entitymesh/nav.nim        selection history (back / breadcrumbs), pure logic
    src/entitymesh/graph.nim      graph in memory, force-directed layout, picking, layout persistence
    src/entitymesh/quadtree.nim   Barnes-Hut quadtree
    src/entitymesh/model.nim      shared types, decay
    src/entitymesh/sqlite.nim     winsqlite3.dll binding
    src/entitymesh/glass.nim      blur-behind switch (copy of Newsboard's)
    src/entitymesh/d2d.nim        Direct2D / DirectWrite vtable bindings (winim has none; copy of EchoChamber's)
