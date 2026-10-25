## Persistence of the "already seen this article" history: article key -> unix
## time it was first seen, as a JSON object in a file the caller names. Used
## for de-duplication across restarts and as the base for "old" decisions.
##
## Reading never raises: a missing or damaged file means "nothing seen before".
## The older plain-array format (a list of keys without times) is migrated in
## with time 0, so those articles read as old instead of brand new.
##
## Saving trims to the `maxKeys` most recently seen keys so the file does not grow
## forever. Keys in `keysToKeep` -- articles still listed in some feed -- are always
## written and count against the limit: dropping one would make it look new again
## after a restart.
##
## Times are unix seconds; MidashiGawa's std/times view is in midashigawa_common/seenfile.

import std/[json, os, tables, algorithm, sets]
import ./atomicwrite

const DefaultMaxSeenKeys* = 500

type SeenMap* = Table[string, int64] | OrderedTable[string, int64]

proc parseSeen*(text: string): OrderedTable[string, int64] =
  result = initOrderedTable[string, int64]()
  try:
    let node = parseJson(text)
    case node.kind
    of JArray:
      for item in node:
        if item.kind == JString: result[item.str] = 0
    of JObject:
      for key, value in node:
        if value.kind == JInt: result[key] = value.getBiggestInt()
    else:
      discard
  except CatchableError:
    result.clear()

proc loadSeen*(path: string): OrderedTable[string, int64] =
  if fileExists(path):
    try: return parseSeen(readFile(path))
    except CatchableError: discard
  initOrderedTable[string, int64]()

proc trimSeen*(seen: SeenMap, maxKeys: int = DefaultMaxSeenKeys,
               keysToKeep: HashSet[string] = initHashSet[string]()): OrderedTable[string, int64] =
  ## The `keysToKeep` keys plus the newest others, at most max(maxKeys, keysToKeep.len) in total.
  var keptEntries, otherEntries: seq[(string, int64)]
  for key, firstSeenAt in seen:
    if key in keysToKeep: keptEntries.add((key, firstSeenAt))
    else: otherEntries.add((key, firstSeenAt))
  otherEntries.sort(proc(left, right: (string, int64)): int = cmp(right[1], left[1])) # newest first
  let roomForOthers = max(maxKeys - keptEntries.len, 0)
  if otherEntries.len > roomForOthers: otherEntries.setLen(roomForOthers)
  result = initOrderedTable[string, int64]()
  for (key, firstSeenAt) in keptEntries: result[key] = firstSeenAt
  for (key, firstSeenAt) in otherEntries: result[key] = firstSeenAt

proc saveSeen*(seen: SeenMap, path: string, maxKeys: int = DefaultMaxSeenKeys,
               keysToKeep: HashSet[string] = initHashSet[string]()) =
  createDir(path.parentDir)
  var root = newJObject()
  for key, firstSeenAt in trimSeen(seen, maxKeys, keysToKeep): root[key] = %firstSeenAt
  writeFileAtomic(path, root.pretty)
