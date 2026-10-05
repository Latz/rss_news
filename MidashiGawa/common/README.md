# midashigawa_common

Code shared by MidashiGawa for Windows and for Wayland, but not by Newsboard
(that is what `feedcore` is for).

| Module | Role |
|---|---|
| `model` | `Headline`, `FeedResult`, conversion from feedcore's `FeedItem`, `mergeResults` |
| `tickerlayout` | `headlineKey`, generic `firstVisibleIndex` / `segmentIndexAt`, `formatAge`, `formatAddedTime`, `tooltipHeight` |
| `ageconfig` | "old after" settings as seconds, `ageSettingsChanged` |
| `seenfile` | the seen-history as `OrderedTable[string, Time]`, capped at 500 |

Programs find it through `--path:"../../common/src"` in their `.nim.cfg` and
need feedcore on the path as well. Tests: `nimble test` in this directory.
