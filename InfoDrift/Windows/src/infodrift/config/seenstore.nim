## Persistence for the "already seen this headline" dedup history, as
## `getConfigDir()/infodrift/seen.json` -- capped so it doesn't grow
## forever across months of refreshes; oldest-seen go first.

import std/[json, os, tables, times, algorithm, sets]
import ./atomicwrite

const MaxSeenKeys = 500 # caps the persisted file so it doesn't grow forever
                        # across months of refreshes; oldest-seen go first.

proc seenKeysFile*(): string =
  ## Location of the persisted seen-history.
  getConfigDir() / "infodrift" / "seen.json"

proc loadSeenItems*(path: string = seenKeysFile()): OrderedTable[string, Time] =
  ## Never raises: a missing or malformed file just means "nothing seen
  ## before", same as a fresh install. Each key maps to the Time it was
  ## first seen -- what "old" is measured from (see model.nim's
  ## firstSeenTime). Also reads the older plain-array format (no
  ## timestamps, from before "old" was based on first-seen time rather
  ## than the feed's own publish date): those keys are migrated in as
  ## already-seen-at-the-epoch, so they read as old immediately rather
  ## than incorrectly looking brand new after an upgrade.
  result = initOrderedTable[string, Time]()
  if not fileExists(path):   # first run
    return
  try:
    let node = parseJson(readFile(path))
    case node.kind
    of JArray: # old format: plain list of keys, no timestamps
      for item in node:
        if item.kind == JString:
          result[item.str] = fromUnix(0)
    of JObject: # current format: key -> unix seconds first seen
      for key, value in node:
        if value.kind == JInt:
          result[key] = fromUnix(value.getInt())
    else:
      discard
  except CatchableError:   # malformed JSON: start over with an empty history
    result = initOrderedTable[string, Time]()

proc saveSeenItems*(items: OrderedTable[string, Time], path: string = seenKeysFile(),
                    keep: HashSet[string] = initHashSet[string]()) =
  ## Persists the "already seen" dedup keys with the time each was first
  ## seen. Keys in `keep` -- headlines still listed in some feed -- are always
  ## written: dropping one would make it look brand new after a restart. The
  ## rest is trimmed to the newest entries so the file stays within
  ## MaxSeenKeys rather than growing indefinitely.
  createDir(path.parentDir)
  # split into entries that must survive (`kept`) and the trimmable rest (`others`)
  var kept, others = newSeq[(string, Time)]()
  for key, time in items:
    if key in keep: kept.add((key, time))
    else: others.add((key, time))
  others.sort(proc(entryA, entryB: (string, Time)): int = cmp(entryB[1].toUnix(), entryA[1].toUnix())) # newest first
  let room = max(MaxSeenKeys - kept.len, 0)   # how many of the others still fit under the cap
  if others.len > room:
    others.setLen(room)
  # file format: JSON object of key -> unix seconds first seen
  var node = newJObject()
  for (key, time) in kept:
    node[key] = %(time.toUnix())
  for (key, time) in others:
    node[key] = %(time.toUnix())
  writeFileAtomic(path, node.pretty)
