## Crash-safe file writes for the persisted state.

import std/os

proc writeFileAtomic*(path, content: string) =
  ## Writes to a temporary sibling and renames it over `path` (which replaces
  ## an existing file), so an interrupted write can never leave a half-written
  ## config/seen/feed-state file behind.
  let tmpPath = path & ".tmp"
  writeFile(tmpPath, content)
  moveFile(tmpPath, path)
