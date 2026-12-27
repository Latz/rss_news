## Writing a file so that nobody reads it half done.
##
## Input:  a path and the text to write.
## Output: the file at that path (by way of <path>.tmp); an OSError or IOError if it cannot be written.
import std/os

proc writeFileAtomic*(path, text: string) =
  ## Written beside the target and renamed over it, so a watcher or an editor never sees half a file.
  ## Input:  path: the file; text: its new content
  ## Output: the file; raises when it cannot be written
  let temp = path & ".tmp"
  writeFile(temp, text)
  moveFile(temp, path)
