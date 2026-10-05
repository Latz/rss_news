## Persistence for per-feed fetch/backoff state (feedcore's FeedState), as
## `getConfigDir()/midashigawa/feedstate.json`. The reading/writing itself
## lives in feedcore/statestore; this module only supplies the default path.

import std/tables
import feedcore/appdata
import ../model
from feedcore/statestore as store import nil

export store.pruneFeedStates

proc feedStateFile*(): string =
  appDataFile("midashigawa", "feedstate.json")

proc loadFeedStates*(path: string = feedStateFile()): Table[string, FeedState] =
  store.loadFeedStates(path)

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  store.saveFeedStates(states, path)
