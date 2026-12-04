## Crash-safe file writes for persisted state.

import std/[os, strutils]

var tempFileCounter {.threadvar.}: int

when defined(windows):
  proc syncFile(descriptor: FileHandle): cint {.importc: "_commit", header: "<io.h>".}
else:
  proc syncFile(descriptor: FileHandle): cint {.importc: "fsync", header: "<unistd.h>".}

proc writeFileAtomic*(path, content: string, private = false) =
  ## Writes to a temporary sibling and renames it over `path` (which replaces
  ## an existing file), so an interrupted write can never leave a half-written
  ## config/seen/feed-state file behind.
  ## The temporary name is unique per process and call, so two writers of the
  ## same file (daemon and app, or two threads) never share one.
  inc tempFileCounter
  let tempPath = path & "." & toHex(getCurrentProcessId(), 4) & "." & $tempFileCounter & ".tmp"
  try:
    let file = open(tempPath, fmWrite)
    try:
      file.write(content)
      file.flushFile()
      # on disk before the rename, so a power loss cannot leave an empty target
      if syncFile(file.getFileHandle) != 0: raise newException(IOError, "cannot sync: " & tempPath)
    finally: file.close()
    # flushFile and close ignore errors, which is where a full disk shows up for buffered data
    if getFileSize(tempPath) != content.len: raise newException(IOError, "incomplete write: " & tempPath)
    if private: setFilePermissions(tempPath, {fpUserRead, fpUserWrite})
    moveFile(tempPath, path)
  except CatchableError:
    try: removeFile(tempPath) except CatchableError: discard
    raise
