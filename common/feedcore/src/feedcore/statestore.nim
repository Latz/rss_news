## Persistence of per-feed fetch/backoff state (types.FeedState) as JSON,
## keyed by feed URL. The caller supplies the path (each app keeps its own
## data directory). Reading is tolerant: a missing or damaged file, an older
## file with fewer fields, or a hand-edited bad value never raises -- every
## feed it cannot read simply starts fresh (always due, no validators).
##
## Written with the long key names. The short names Newsboard used before
## (noChange, errors, notFound, status, checked, success, next) are still read.

import std/[json, os, tables, times, sets, strutils, parseutils]
import ./[types, atomicwrite, jsonfields]

const MaxStoredCount = 10_000 ## sanity bound for the counters of a hand-edited file

proc loadFeedStates*(path: string): Table[string, FeedState] =
  result = initTable[string, FeedState]()
  if not fileExists(path): return
  try:
    let root = parseJson(readFile(path))
    if root.kind != JObject: return
    for url, value in root:
      if value.kind != JObject: continue
      var state = defaultFeedState()
      value.strField("etag", state.etag)
      value.strField("lastModified", state.lastModified)
      value.strField("redirectUrl", state.redirectUrl)
      var hashText = ""
      value.strField("bodyHash", hashText)
      var hash = 0'u64
      if hashText.len in 1 .. 16 and parseHex(hashText, hash) == hashText.len: state.bodyHash = hash   # damaged: no hash
      value.timeField(["lastCheckedAt", "checked"], state.lastCheckedAt)
      value.timeField(["lastSuccessAt", "success"], state.lastSuccessAt)
      value.timeField(["nextEligibleCheck", "next"], state.nextEligibleCheck)
      value.intField(["consecutiveNoChangeCount", "noChange"], state.consecutiveNoChangeCount, 0, MaxStoredCount)
      value.intField(["consecutiveErrorCount", "errors"], state.consecutiveErrorCount, 0, MaxStoredCount)
      value.intField(["consecutive404Count", "notFound"], state.consecutive404Count, 0, MaxStoredCount)
      value.intField(["lastStatus", "status"], state.lastStatus)
      value.intField("serverHintSec", state.serverHintSec, 0, MaxServerHintSec)
      value.boolField("disabled", state.disabled)
      result[url] = state
  except CatchableError:
    result.clear()

proc saveFeedStates*(states: Table[string, FeedState], path: string) =
  createDir(path.parentDir)
  var root = newJObject()
  for url, state in states:
    root[url] = %*{
      "etag": state.etag,
      "lastModified": state.lastModified,
      "redirectUrl": state.redirectUrl,
      "bodyHash": (if state.bodyHash == 0: "" else: toHex(state.bodyHash)),
      "lastCheckedAt": state.lastCheckedAt.toUnix(),
      "lastSuccessAt": state.lastSuccessAt.toUnix(),
      "consecutiveNoChangeCount": state.consecutiveNoChangeCount,
      "consecutiveErrorCount": state.consecutiveErrorCount,
      "consecutive404Count": state.consecutive404Count,
      "nextEligibleCheck": state.nextEligibleCheck.toUnix(),
      "disabled": state.disabled,
      "lastStatus": state.lastStatus,
      "serverHintSec": state.serverHintSec,
    }
  writeFileAtomic(path, root.pretty)

proc pruneFeedStates*(states: Table[string, FeedState], validUrls: seq[string]): Table[string, FeedState] =
  ## Drops entries for feed URLs that are no longer configured, so removing a
  ## feed does not leave an orphaned etag/backoff entry behind forever.
  let valid = validUrls.toHashSet()
  result = initTable[string, FeedState]()
  for url, state in states:
    if url in valid: result[url] = state
