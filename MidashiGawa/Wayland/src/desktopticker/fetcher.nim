## Feed loading for the ticker, on top of the shared feedcore loader
## (conditional GET with ETag/Last-Modified, gzip/br, charset handling, XML
## repair, HTML sanitising, last-good items for failed feeds).
##
## feedcore fetches on a background thread; this module keeps the per-feed
## state between refreshes and keeps the Future API the UI already uses:
## `fetchAllAsync` returns a Future that `pollFetch` completes -- the main
## loop calls pollFetch from its existing asyncdispatch poll timer.

import std/[asyncdispatch, tables, sets]
import ./model
import feedcore/appdata
import feedcore/statestore
from feedcore/types as core import nil
from feedcore/fetcher as fc import nil
from feedcore/fetchschedule as sched import nil

const
  UserAgent = "DesktopTicker/1.0"
  NotFoundThreshold = 8

proc feedStateFile(): string = appDataFile("desktopticker", "feedstate.json")

var
  feedStatesLoaded: bool
  feedStates: Table[string, core.FeedState]
  lastGoodItems: Table[string, seq[core.FeedItem]]
  pendingFeeds: seq[string]
  pending: Future[seq[FeedResult]]

proc fetchAllAsync*(feeds: seq[string], timeoutSec: int, maxItemsPerFeed: int,
                    maxAgeSeconds: int): Future[seq[FeedResult]] =
  ## Starts a fetch of all `feeds` (every feed, every time -- the ticker's own
  ## refresh timer is the schedule). The future fails if the previous fetch is
  ## still running; call pollFetch() regularly to complete it.
  result = newFuture[seq[FeedResult]]("fetchAllAsync")
  if pending != nil and not pending.finished:
    result.fail(newException(ValueError, "previous fetch still running"))
    return
  let policy = fc.FetchPolicy(
    timeoutSec: timeoutSec, maxItemsPerFeed: maxItemsPerFeed, maxAgeSeconds: maxAgeSeconds,
    bypassSchedule: true, bypassDisabled: true, notFoundThreshold: NotFoundThreshold,
    baseIntervalSec: 600, userAgent: UserAgent, maxWorkers: 6)
  if not feedStatesLoaded:
    feedStates = loadFeedStates(feedStateFile())   # ETag/backoff survive a restart
    feedStatesLoaded = true
  let states = sched.withoutConditionalForUncached(feedStates, feeds, lastGoodItems)
  if not fc.fetchAllAsync(feeds, states, initHashSet[string](), policy):
    result.fail(newException(ValueError, "fetch thread busy"))
    return
  pendingFeeds = feeds
  pending = result

proc pollFetch*() =
  ## Completes the pending future once the fetch thread has delivered.
  if pending == nil or pending.finished: return
  let (ready, results) = fc.pollResults()
  if not ready: return
  for fetched in results: feedStates[fetched.url] = fetched.newState
  try: saveFeedStates(pruneFeedStates(feedStates, pendingFeeds), feedStateFile())
  except CatchableError: discard   # state is a cache; a failed write must not break the ticker
  pending.complete(mergeResults(pendingFeeds, results, lastGoodItems))
