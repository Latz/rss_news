## Persistence of the "already seen this article" history: article key -> unix
## time it was first seen, as a JSON object in a file the caller names. Used
## for de-duplication across restarts and as the base for "old" decisions.
##
## Reading never raises: a missing or damaged file means "nothing seen before".
## The older plain-array format (a list of keys without times) is migrated in
## with time 0, so those articles read as old instead of brand new.
##
## Saving trims to the `cap` most recently seen keys so the file does not grow
## forever. Keys in `keep` -- articles still listed in some feed -- are always
## written and count against the cap: dropping one would make it look new again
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

proc trimSeen*(seen: SeenMap, cap: int = DefaultMaxSeenKeys,
               keep: HashSet[string] = initHashSet[string]()): OrderedTable[string, int64] =
  ## The `keep` keys plus the newest others, at most max(cap, keep.len) in total.
  var kept, others: seq[(string, int64)]
  for key, seenAt in seen:
    if key in keep: kept.add((key, seenAt))
    else: others.add((key, seenAt))
  others.sort(proc(first, second: (string, int64)): int = cmp(second[1], first[1])) # newest first
  let room = max(cap - kept.len, 0)
  if others.len > room: others.setLen(room)
  result = initOrderedTable[string, int64]()
  for (key, seenAt) in kept: result[key] = seenAt
  for (key, seenAt) in others: result[key] = seenAt

proc saveSeen*(seen: SeenMap, path: string, cap: int = DefaultMaxSeenKeys,
               keep: HashSet[string] = initHashSet[string]()) =
  createDir(path.parentDir)
  var root = newJObject()
  for key, seenAt in trimSeen(seen, cap, keep): root[key] = %seenAt
  writeFileAtomic(path, root.pretty)
