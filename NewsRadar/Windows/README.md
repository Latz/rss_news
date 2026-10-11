# NewsRadar

Spatial + temporal RSS dashboard for Windows, written in Nim. News items are geo-coded and drawn as pins on a
Direct2D vector map; a histogram timeline at the bottom filters/plays them back in time.
Single ~950 KB exe, no runtime dependencies beyond system DLLs (d2d1, dwrite, winhttp); fetching and parsing come from the shared `common/feedcore` (gzip/deflate via zippy, Brotli compiled in).

## Build / run

```
nimble install winim           # only build-time dependency
nim c -d:release -o:newsradar.exe src/newsradar.nim
newsradar.exe                  # live feeds, cached in %APPDATA%\newsradar\
newsradar.exe --demo           # 5,000 synthetic items, touches no files
nim c -r -d:console tests/test_core.nim
```

Feeds live in `%APPDATA%\newsradar\feeds.txt` (`name | url | home-lat | home-lon | regional(1/0) | category`).
The three defaults are best-effort URLs; edit them freely. `home-*` is the publisher location used as the
low-confidence fallback pin.

## Controls

| Input | Action |
|---|---|
| drag / wheel / double-click | pan / zoom at cursor / zoom in |
| click pin or list row | select (list click also flies there); Enter or card click opens in browser |
| click cluster | zoom into it |
| timeline | drag handles, drag window, click = centre window, double-click = full range |
| `Space` | auto-play (sliding time window sweeps the range in ~25 s) |
| `1` `2` `3` | 24 h / 7 d / 30 d |
| `H` | heatmap |
| `G`, then drag | draw circular geofence (centre → radius); right-click inside a fence deletes it |
| `R`, `B`, `Tab`, `Home`, `F1` | refresh, bookmark, toggle list, back to Kassel, help |

## How it works

| File | Role |
|---|---|
| `src/d2d.nim` | hand-written Direct2D/DirectWrite COM vtable bindings (winim ships none) |
| `src/newsradar.nim` | window, input, map/pin/cluster/heatmap/timeline rendering, fetch thread |
| `src/geo.nim` | data model, Web-Mercator, gazetteer (~145 places incl. Nordhessen districts, landmarks, A44/A7…), rule-based geo-parser, category + importance heuristics |
| `src/feed.nim` | feedcore `FeedItem` -> `Article` (category, importance, GeoRSS or `locate`) |
| `src/fetcher.nim` | feedcore's fetch API (conditional GET, per-feed backoff, `feedstates.json`) and the User-Agent |
| `src/store.nim` | article cache (TSV), feeds, geofences under `%APPDATA%\newsradar` |
| `src/mapdata.nim` | embedded coarse Germany + Hessen outlines |

**Geo-parser confidence**: GeoRSS point/`geo:lat,long` → 1.0. Otherwise the best gazetteer hit scores by
specificity (landmark .92 > district .86 > city .80 > infrastructure .62 > region .42), minus for teaser-only /
tag-only matches, ± a publisher-distance weight for regional feeds; German adjective forms ("Kasseler") and
34xxx postal codes match too. No match → publisher home at 0.2. Confidence drives pin opacity.

**Rendering**: the full scene is drawn into an offscreen bitmap only when something changed; frames that merely
animate pulse rings blit that bitmap and draw the rings. Pins are grid-clustered in screen space per frame;
identical-location pins spiral out at zoom ≥ 14.5; the heatmap bins weights into a coarse grid first.

## Measured (this machine, Win10, 5,000 pins, release build)

| Target | Result |
|---|---|
| Idle CPU | 0.000 s over 8 s (blocking `GetMessage`; no timers other than 30 s tick / 15 min fetch) |
| Pulse animation (fresh items visible, window focused) | ~0.6 % of a core; stops when unfocused/minimised |
| Frame cost, scripted pan/zoom sweep zoom 4→15, 5,000 pins | avg 6–7 ms, p95 ≈ 10–11 ms, max ≈ 24 ms (CPU submit time, includes GPU back-pressure) |
| Working set | 36–45 MB (varies run to run; Direct2D itself is ~30 MB of it) |
| Startup | window with dark placeholder ≈ 145 ms, first map frame ≈ 420 ms |

## Known gaps vs. the original brief

* **Startup < 100 ms is not met.** The window appears at ~145 ms, but Direct2D factory + GPU render-target creation
  costs ~300 ms on this machine, so the first map frame is ~420 ms.
* **Memory < 45 MB** is met on most runs but sits at the limit (observed 36–45 MB).
* **No OSM tile layer / DirectComposition.** The map is vector only (coarse Germany/Hessen outlines, graticule,
  gazetteer labels), rendered through an HWND render target. Outlines are hand-simplified (~5–10 km) — fine for
  orientation, not for street-level work. At high zoom you see labels and pins, not streets.
* **No SQLite/R-tree.** A TSV cache loads 5k articles in a few ms. Feeds are fetched and parsed by feedcore (it brings zippy/brotli);
  the GeoRSS and category fields were added to its `FeedItem` for this app.
* **Geofences are circles** (centre + radius), not polygons/boxes. Items inside a fence get a gold ring and sort to
  the top of the list; there are no toast/sound alerts.
* The pulse animation is the one thing that wakes the process while "idle"; it only runs while fresh (< 2 h)
  items are on screen and the window is active.
* Default feed URLs, gazetteer coordinates and PLZ table are from memory and approximate; verify before relying on them.
* Not tested: multi-monitor DPI changes, High Contrast mode, very small windows (< 640 px wide is blocked).
