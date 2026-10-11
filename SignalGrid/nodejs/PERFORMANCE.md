# Performance

Measure with `npx tsx src/cli.ts --synth 5000 --timing` (headless, writes `timing.txt` to the data dir).
Targets (from the Nim version): <16 ms per keypress, ~0 idle CPU.

| Path | Before | After |
|---|---|---|
| draw+flush per j/k (median) | 8.0 ms | 4.4 ms |
| draw, idle/no change | 7.9 ms | 0.7 ms |
| recompute | 21 ms | 8.6 ms |
| related() | 6.7 ms | 3.3 ms |
| saveCache (sync) | 15 ms | 13 ms (unchanged) |

## Done
- INTEL "also covered by" cached per selection (`tui/view.ts`, `Store.gen`).
- Engine clock tick re-renders only on minute change (`engine.ts`), was every second.
- A keypress renders once (`Store.emitNow`), was twice.
- Token signatures: `Uint32Array(8)`, int popcount, exact low-byte FNV, no regex per char (`analytics.ts`).

- Cache writes after a settle and every 30 s use `saveCacheAsync` (disk write off the event loop, one in flight);
  `stop()` and the daemon pre-ack flush stay synchronous on purpose.
- Feed bodies are capped at 10 MB (`http.ts` `readCapped`), was unbounded.

- ETag / Last-Modified persisted in `feedmeta.tsv`; conditional GET only while the feed still has cached stories (`engine.ts`).
- Re-fetch times get 10 % jitter so feeds drift apart instead of refreshing in lockstep.
- Search matches against a cached lowercase title (`lowTitle`), rebuildView with query 2.4 -> 0.8 ms; exclusion check uses it too.
- `fnv64` on two 32-bit halves (no BigInt per byte); `words()` without regex per char; `contentWords` cached per story.
- `applyRatings` folding: lead -> followers map instead of a full scan per rating.
- Daemon: persistent link set for ingest dedupe, `ack` and `listFeeds` in parallel, reconnect clears old retry/poll timers.
- `colorCache` capped at 4096 entries.

## Not done (measured as negligible)
- Per-frame loops in header / sources pane and `cellText` memoization: a whole idle frame costs 0.7 ms, so there is nothing to win.
- Serialization in `saveCache` still runs inline (~13-15 ms at 5000 stories); only the disk write is async.
- Idle CPU in a live session: run `npx tsx src/cli.ts --cpu-log` (add `--offline` for the baseline), leave it untouched for
  1-2 minutes, quit; `cpu.txt` in the data dir has CPU seconds, frames and RSS per 10 s with an idle/busy flag.
  Target: ~0 s per interval in `idle` lines (fetching / AI / daemon pulls count as `busy`).
