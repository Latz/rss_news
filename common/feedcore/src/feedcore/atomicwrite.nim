## Crash-safe file writes for persisted state.

import std/[os, strutils]

var tmpCounter {.threadvar.}: int

proc writeFileAtomic*(path, content: string) =
  ## Writes to a temporary sibling and renames it over `path` (which replaces
  ## an existing file), so an interrupted write can never leave a half-written
  ## config/seen/feed-state file behind.
  ## The temporary name is unique per process and call, so two writers of the
  ## same file (daemon and app, or two threads) never share one.
  inc tmpCounter
  let tmpPath = path & "." & toHex(getCurrentProcessId(), 4) & "." & $tmpCounter & ".tmp"
  try:
    writeFile(tmpPath, content)
    moveFile(tmpPath, path)
  except CatchableError:
    try: removeFile(tmpPath) except CatchableError: discard
    raise
