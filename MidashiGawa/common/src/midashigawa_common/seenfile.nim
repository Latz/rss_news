## The "already seen this headline" history of a MidashiGawa program: headline
## key -> Time first seen (what "old" is measured from), capped at 500 keys.
## The file format and trimming live in feedcore/seenstore; this module is the
## std/times view of it.

import std/[tables, times, sets]
from feedcore/seenstore as store import nil

const MaxSeenKeys* = 500

proc loadSeenItems*(path: string): OrderedTable[string, Time] =
  ## Never raises; also reads the old plain-array format (keys get epoch time).
  result = initOrderedTable[string, Time]()
  for key, seenAt in store.loadSeen(path): result[key] = fromUnix(seenAt)

proc saveSeenItems*(items: OrderedTable[string, Time], path: string,
                    keep: HashSet[string] = initHashSet[string]()) =
  ## `keep`: headlines still listed in some feed -- always written, however old.
  var unix = initOrderedTable[string, int64]()
  for key, time in items: unix[key] = time.toUnix()
  store.saveSeen(unix, path, MaxSeenKeys, keep)
