## Persistence for per-feed fetch/backoff state (see model.nim's FeedState),
## as `getConfigDir()/infodrift/feedstate.json`.

import std/[json, os, tables, times, sets]
import ../model
import ./atomicwrite

proc feedStateFile*(): string =
  ## Location of the persisted per-feed state.
  getConfigDir() / "infodrift" / "feedstate.json"

proc loadFeedStates*(path: string = feedStateFile()): Table[string, FeedState] =
  ## Never raises: a missing or malformed file just means every feed starts
  ## fresh (defaultFeedState: always due, no conditional headers, not
  ## disabled) -- same fail-open philosophy as loadSeenItems/loadConfig.
  ## Keyed by feed URL. Each field is read individually so a file from an
  ## older version (missing newer fields) or a hand-edited bad value still
  ## loads the rest.
  result = initTable[string, FeedState]()
  if not fileExists(path):
    return
  try:
    let node = parseJson(readFile(path))
    if node.kind != JObject:
      return
    for url, value in node:
      if value.kind != JObject:
        continue
      # start from defaults and overwrite each field that is present with the right type
      var state = defaultFeedState()
      if value.hasKey("etag") and value["etag"].kind == JString:
        state.etag = value["etag"].str
      if value.hasKey("lastModified") and value["lastModified"].kind == JString:
        state.lastModified = value["lastModified"].str
      if value.hasKey("lastCheckedAt") and value["lastCheckedAt"].kind == JInt:
        state.lastCheckedAt = fromUnix(value["lastCheckedAt"].getInt())
      if value.hasKey("lastSuccessAt") and value["lastSuccessAt"].kind == JInt:
        state.lastSuccessAt = fromUnix(value["lastSuccessAt"].getInt())
      if value.hasKey("consecutiveNoChangeCount") and value["consecutiveNoChangeCount"].kind == JInt:
        state.consecutiveNoChangeCount = value["consecutiveNoChangeCount"].getInt()
      if value.hasKey("consecutiveErrorCount") and value["consecutiveErrorCount"].kind == JInt:
        state.consecutiveErrorCount = value["consecutiveErrorCount"].getInt()
      if value.hasKey("consecutive404Count") and value["consecutive404Count"].kind == JInt:
        state.consecutive404Count = value["consecutive404Count"].getInt()
      if value.hasKey("nextEligibleCheck") and value["nextEligibleCheck"].kind == JInt:
        state.nextEligibleCheck = fromUnix(value["nextEligibleCheck"].getInt())
      if value.hasKey("disabled") and value["disabled"].kind == JBool:
        state.disabled = value["disabled"].getBool()
      if value.hasKey("lastStatus") and value["lastStatus"].kind == JInt:
        state.lastStatus = value["lastStatus"].getInt()
      result[url] = state
  except CatchableError:   # malformed JSON: every feed starts fresh
    result = initTable[string, FeedState]()

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  ## Writes all states as one JSON object keyed by feed URL (times as unix
  ## seconds); the field names must match those read in loadFeedStates.
  createDir(path.parentDir)
  var node = newJObject()
  for url, state in states:
    node[url] = %*{
      "etag": state.etag,
      "lastModified": state.lastModified,
      "lastCheckedAt": state.lastCheckedAt.toUnix(),
      "lastSuccessAt": state.lastSuccessAt.toUnix(),
      "consecutiveNoChangeCount": state.consecutiveNoChangeCount,
      "consecutiveErrorCount": state.consecutiveErrorCount,
      "consecutive404Count": state.consecutive404Count,
      "nextEligibleCheck": state.nextEligibleCheck.toUnix(),
      "disabled": state.disabled,
      "lastStatus": state.lastStatus,
    }
  writeFileAtomic(path, node.pretty)

proc pruneFeedStates*(states: Table[string, FeedState], validUrls: seq[string]): Table[string, FeedState] =
  ## Drops entries for feed URLs no longer in Config.feeds, so removing a
  ## feed in Settings doesn't leave an orphaned etag/backoff entry behind
  ## forever in feedstate.json.
  let valid = validUrls.toHashSet()
  result = initTable[string, FeedState]()
  for url, state in states:
    if url in valid:
      result[url] = state
