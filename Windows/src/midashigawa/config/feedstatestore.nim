## Persistence for per-feed fetch/backoff state (see model.nim's FeedState),
## as `getConfigDir()/midashigawa/feedstate.json`.

import std/[json, os, tables, times, sets]
import ../model
import ./atomicwrite

proc feedStateFile*(): string =
  getConfigDir() / "midashigawa" / "feedstate.json"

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
    for url, v in node:
      if v.kind != JObject:
        continue
      var st = defaultFeedState()
      if v.hasKey("etag") and v["etag"].kind == JString:
        st.etag = v["etag"].str
      if v.hasKey("lastModified") and v["lastModified"].kind == JString:
        st.lastModified = v["lastModified"].str
      if v.hasKey("lastCheckedAt") and v["lastCheckedAt"].kind == JInt:
        st.lastCheckedAt = fromUnix(v["lastCheckedAt"].getInt())
      if v.hasKey("lastSuccessAt") and v["lastSuccessAt"].kind == JInt:
        st.lastSuccessAt = fromUnix(v["lastSuccessAt"].getInt())
      if v.hasKey("consecutiveNoChangeCount") and v["consecutiveNoChangeCount"].kind == JInt:
        st.consecutiveNoChangeCount = v["consecutiveNoChangeCount"].getInt()
      if v.hasKey("consecutiveErrorCount") and v["consecutiveErrorCount"].kind == JInt:
        st.consecutiveErrorCount = v["consecutiveErrorCount"].getInt()
      if v.hasKey("consecutive404Count") and v["consecutive404Count"].kind == JInt:
        st.consecutive404Count = v["consecutive404Count"].getInt()
      if v.hasKey("nextEligibleCheck") and v["nextEligibleCheck"].kind == JInt:
        st.nextEligibleCheck = fromUnix(v["nextEligibleCheck"].getInt())
      if v.hasKey("disabled") and v["disabled"].kind == JBool:
        st.disabled = v["disabled"].getBool()
      if v.hasKey("lastStatus") and v["lastStatus"].kind == JInt:
        st.lastStatus = v["lastStatus"].getInt()
      result[url] = st
  except CatchableError:
    result = initTable[string, FeedState]()

proc saveFeedStates*(states: Table[string, FeedState], path: string = feedStateFile()) =
  createDir(path.parentDir)
  var node = newJObject()
  for url, st in states:
    node[url] = %*{
      "etag": st.etag,
      "lastModified": st.lastModified,
      "lastCheckedAt": st.lastCheckedAt.toUnix(),
      "lastSuccessAt": st.lastSuccessAt.toUnix(),
      "consecutiveNoChangeCount": st.consecutiveNoChangeCount,
      "consecutiveErrorCount": st.consecutiveErrorCount,
      "consecutive404Count": st.consecutive404Count,
      "nextEligibleCheck": st.nextEligibleCheck.toUnix(),
      "disabled": st.disabled,
      "lastStatus": st.lastStatus,
    }
  writeFileAtomic(path, node.pretty)

proc pruneFeedStates*(states: Table[string, FeedState], validUrls: seq[string]): Table[string, FeedState] =
  ## Drops entries for feed URLs no longer in Config.feeds, so removing a
  ## feed in Settings doesn't leave an orphaned etag/backoff entry behind
  ## forever in feedstate.json.
  let valid = validUrls.toHashSet()
  result = initTable[string, FeedState]()
  for url, st in states:
    if url in valid:
      result[url] = st
