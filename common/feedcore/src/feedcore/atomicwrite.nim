## Crash-safe file writes for persisted state.

import std/[os, strutils]

var tempFileCounter {.threadvar.}: int

proc writeFileAtomic*(path, content: string) =
  ## Writes to a temporary sibling and renames it over `path` (which replaces
  ## an existing file), so an interrupted write can never leave a half-written
  ## config/seen/feed-state file behind.
  ## The temporary name is unique per process and call, so two writers of the
  ## same file (daemon and app, or two threads) never share one.
  inc tempFileCounter
  let tempPath = path & "." & toHex(getCurrentProcessId(), 4) & "." & $tempFileCounter & ".tmp"
  try:
    writeFile(tempPath, content)
    moveFile(tempPath, path)
  except CatchableError:
    try: removeFile(tempPath) except CatchableError: discard
    raise
