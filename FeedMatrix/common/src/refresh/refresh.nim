## Feed refresh: feedcore's threaded fetcher, results stored via ingest. The per-feed HTTP/backoff state
## (FeedState) lives in a JSON file next to the database (feedcore/statestore); feed.last_fetch / feed.error are for display.
##
## Input:  see cycle (database, state file, policy), results (database, fetched results), policy (manual, workers).
## Output: see there; this file only passes on the three modules and the fetcher's NotifyProc.
import feedcore/fetcher
import policy, results, cycle
export fetcher.NotifyProc
export policy, results, cycle
