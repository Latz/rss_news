## StoryArc's own feed fetching (used when no feeddaemon delivers): feedcore's fetcher.
##
## `startFetch` hands all feeds to `fetchAllAsync` (worker pool, same-host politeness gap, conditional GET with
## ETag/Last-Modified, per-feed state in feedstate.json); when the cycle is done the fetch thread posts WM_FEED, and the
## UI thread collects the outcome with `collect`. StoryArc fetches only on start and on F5, so the schedule is always
## bypassed; what stays useful is the conditional GET (an unchanged feed answers 304 and costs nothing).
import std/[os, sets, tables]
import winim/lean
import feedcore/[fetcher, statestore]
import model, rss, store

const WM_FEED* = WM_APP + 1

type CycleResult* = object
  ready*: bool                 ## a cycle finished since the last call
  articles*: seq[Article]      ## everything the successful feeds returned (new or not)
  failed*: int                 ## feeds that could not be fetched
  firstError*: string          ## "<feed url>: <reason>" of the first failure

var
  states: Table[string, FeedState]
  statesLoaded = false
  fetchRunning* = false

proc statePath(): string = appDir() / "feedstate.json"

proc notifyWake(context: int) {.nimcall, gcsafe.} =
  ## Runs on the fetch thread: only wakes the UI thread.
  PostMessage(cast[HWND](context), WM_FEED, 0, 0)

proc startFetch*(hwnd: HWND, urls: seq[string]) =
  ## No-op while a previous cycle runs.
  if fetchRunning: return
  if not statesLoaded:
    states = loadFeedStates(statePath())
    statesLoaded = true
  let policy = FetchPolicy(timeoutSec: 20, maxItemsPerFeed: 200, maxAgeSeconds: 0, bypassSchedule: true,
                           bypassDisabled: true, notFoundThreshold: DefaultNotFoundThreshold, baseIntervalSec: 1800,
                           userAgent: "StoryArc/1.0", maxWorkers: 6)
  fetchRunning = fetchAllAsync(urls, states, initHashSet[string](), policy, notifyWake, int(hwnd))

proc collect*(feedUrls: seq[string]): CycleResult =
  ## Call on WM_FEED. `feed` of every article is its index in `feedUrls`.
  let (ready, results) = pollResults()
  if not ready: return
  fetchRunning = false
  result.ready = true
  for r in results:
    states[r.url] = r.newState
    if not r.ok:
      inc result.failed
      if result.firstError.len == 0: result.firstError = r.url & ": " & r.error
      continue
    var idx = -1
    for i, u in feedUrls:
      if u == r.url:
        idx = i
        break
    if idx < 0: continue
    for fi in r.items:
      let it = toRaw(fi)
      if it.title.len > 0 and it.link.len > 0 and it.ts > 0:
        result.articles.add Article(ts: it.ts, feed: int16(idx), link: it.link, title: it.title,
                                    snippet: it.summary, parent: -1)
  states = pruneFeedStates(states, feedUrls)
  saveFeedStates(states, statePath())
