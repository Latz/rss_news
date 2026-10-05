## Persistence for the "already seen this headline" dedup history, as
## `getConfigDir()/midashigawa/seen.json`, capped at 500 keys. The storage
## logic lives in midashigawa_common/seenfile (shared with the Wayland
## version); this module supplies the default path.

import std/[tables, times, sets]
import feedcore/appdata
from midashigawa_common/seenfile as shared import nil

proc seenKeysFile*(): string =
  appDataFile("midashigawa", "seen.json")

proc loadSeenItems*(path: string = seenKeysFile()): OrderedTable[string, Time] =
  shared.loadSeenItems(path)

proc saveSeenItems*(items: OrderedTable[string, Time], path: string = seenKeysFile(),
                    keep: HashSet[string] = initHashSet[string]()) =
  ## `keep`: headlines still listed in some feed -- always written, however old.
  shared.saveSeenItems(items, path, keep)
