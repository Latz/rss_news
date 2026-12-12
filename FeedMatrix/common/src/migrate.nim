## One-time takeover of the data folder of the time when the program was called "reader".
import std/os

proc takeOverOldData*(configDir: string) =
  ## `<configDir>/reader` becomes `<configDir>/feedmatrix` (database files renamed with it), unless the new one exists.
  let oldDir = configDir / "reader"
  let newDir = configDir / "feedmatrix"
  if not fileExists(oldDir / "reader.db") or dirExists(newDir): return   # "reader" alone could be another program's folder
  try:
    moveDir(oldDir, newDir)
    for suffix in ["", "-wal", "-shm", ".bak-sync"]:   # the database and its side files
      if fileExists(newDir / "reader.db" & suffix): moveFile(newDir / "reader.db" & suffix, newDir / "feedmatrix.db" & suffix)
  except CatchableError: discard   # shortcut: a half-done move starts fresh, the old files are not deleted
