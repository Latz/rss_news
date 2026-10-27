# Changelog - EntityMesh

Generated from the git history (`git log -- EntityMesh`), newest first; the hash is the commit.

## 2026-10-26
- Share one SQLite binding (common/sqlite) and one imgui copy: point EchoChamber, EntityMesh, NewsGist, DevFeed and InfoDrift at them `74bee09`
- EntityMesh: self-explanatory variable names (no behaviour change) `0b69e9d`
- newsboard: autostart setting in the settings dialog, translations and template updated `343d0fc`

## 2026-10-25
- newsboard, Ambient, EchoChamber, EntityMesh, MidashiGawa, SignalGrid: build with --opt:speed instead of --opt:size `a07c0ee`

## 2026-10-22
- EntityMesh: fewer false entities (contractions, function words, name particles), AI deny list and sweep `68ebfae`
- EntityMesh: corrections (change type, not an entity), news ticker weight, full re-analysis when the extraction version changes, New York / Premier League name fixes `29851ba`

## 2026-10-21
- EntityMesh: duplicate hints with merge (⇄), new links between big entities (✦), media spectrum in the panel, chips and list order kept between sessions `4d7f5ab`
- EntityMesh: rising order (A), new since last time, watch list (W) with header badge, author layer from the bylines (6) `6792fb5`

## 2026-10-19
- EntityMesh: backlog check skips its 50 ms scan while no article was added, publish trace split into load / backlog / topics, measured numbers in the README `ffcc326`
- EntityMesh: skip off-screen cluster hulls, id index for breadcrumbs and the snapshot hand-over, no copy of the rest of the text per sentence end `72c43b4`
- EntityMesh: cache DirectWrite text layouts (overview labels 15 -> 5 ms per frame at 21k nodes) `4485191`
- EntityMesh: trace covers the sim tick, present and the worker's publish/analyze; foldName in one pass (snapshot rebuild at 21k nodes 123 -> 7 ms) `8fb74b5`
- EntityMesh: create the window at its final size (SetWindowPos cost ~45 ms at start), trace stage for app init `15bbf8d`
- EntityMesh: list logic (search key, rows, stepping) moved to listview.nim with tests `0a336f2`
- EntityMesh: theme button next to the help button `f12bd94`
- EntityMesh: German genitives fold into the name, list search ignores case, umlauts and accents `63c4d66`
- EntityMesh: keyboard walk through the list, cached list rows, tooltip stays in the window, READMEs and help brought up to date `202df20`
- EntityMesh: neighbour dots drawn before all labels so no dot covers a label at the top of the ring `8752a56`
- EntityMesh: node stepper (neighbours / label density), hover highlight, spread labels, drop the F key `e13c032`
- EntityMesh: theme choice (automatic/light/dark), help window, timeline for the headlines `abe61f1`
- EntityMesh: neighbours move along arcs, light pulse runs along the edges after an entity change `5d8c328`
- EntityMesh: lead image on the headline card, choreographed entity transition `55be071`
- EntityMesh: list search, animated neighbourhood and side panel, headline description card, hand cursor `3827ea3`
- EntityMesh: list + neighbourhood view as default, calmer full graph, glass settings dialog with feed editor `e7b941c`

## 2026-10-14
- EntityMesh: strongest-chain search between two entities (pathfinding, overlay with article cards), clustering, Linux/Windows front ends `0267a13`
- EntityMesh store: hopArticle breaks timestamp ties by article id; test the tie `6a64e74`
- EntityMesh worker: answer path requests with the joining article per hop; test hopArticle `63f895f`
- EntityMesh store: hopArticle - the newest article joining two entities and how many there are `93f07ff`
- EntityMesh bench_tick: report the fastest of several runs, run the incremental snapshot with advancing time `49be4c2`
- EntityMesh: adjacency built by the worker, satellite anchors without reading all edges, setSnapshot ~4x faster on the UI thread `dbe3de9`
- EntityMesh: shared core in common/, Linux port (GTK 4 + Cairo), performance audit - cheaper snapshots, label grid, batched edges, adjacency-based edge candidates `4127482`
- EntityMesh: satellites get their own label budget so they fade in between zoom 0.9 and 1.2 `f9bfcd8`
- EntityMesh: a selected satellite and its neighbourhood stay visible at any zoom `7922157`
- EntityMesh: fit the view to the 400 strongest nodes, show the zoom level in the header `aa0b384`
- EntityMesh: threaded repulsion, satellites beyond the simulated core, incremental snapshots, bottom-up quadtree `e011464`

## 2026-10-13
- EntityMesh: performance audit - hover without tree rebuild, quickselect bounds, draw only edges between labelled nodes `0f2d085`
- EntityMesh: fade the hover focus in and out smoothly, including labels and node-to-node switches `0c32d63`
- EntityMesh: show 'articles analysed' in the header, green when all are analysed, red while some are pending `2ab6161`
- EntityMesh: stop the layout from restarting at full heat on every snapshot and on resume `1e382b7`

## 2026-10-12
- Switch all tests to unittest2 `a1ace6d`

## 2026-10-11
- Add EntityMesh `8a59050`
