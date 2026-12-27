## How a cycle fetches: timeouts, limits, backoff.
##
## Input:  whether the user asked for the refresh, and the number of workers.
## Output: a FetchPolicy for feedcore's fetcher.
import feedcore/fetcher

proc defaultPolicy*(manual = false, workers = 16): FetchPolicy =
  ## How FeedMatrix fetches: time limits, intervals, threads.
  ## Input:  manual: true = asked for by the user: also feeds that are not due or were switched off after errors; workers:
  ##         parallel threads
  ## Output: the policy for feedcore's fetcher
  FetchPolicy(timeoutSec: 20, maxItemsPerFeed: 200, maxAgeSeconds: 0, bypassSchedule: manual, bypassDisabled: manual,
              notFoundThreshold: 3, baseIntervalSec: 30 * 60, userAgent: "FeedMatrix/0.1", maxWorkers: workers, jitterPercent: 10, streamResults: true)
