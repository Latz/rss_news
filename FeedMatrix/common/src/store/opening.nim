## Opening the database, with the version check.
##
## Input:  the path of the database file.
## Output: the open database, created with the schema if it is new; a SqliteError if its version is another one.
##         schemaVersion: its version number.
import std/os
import sqlite
import schema

proc schemaVersion*(db: PDb): int =
  ## The version of the database's tables.
  ## Input:  db: the store
  ## Output: the number, 0 = a new, empty database
  let st = db.prepare("PRAGMA user_version")
  defer: finalize(st)
  if st.step(): int(st.colInt(0)) else: 0

proc openStore*(path: string): PDb =
  ## Opens the database, a new one gets the schema. One of an earlier version is refused and left as it is.
  ## Input:  path: the database file, its folder is made if missing
  ## Output: the open store, the caller closes it; raises when it is refused or cannot be opened
  createDir(parentDir(path))
  result = openDb(path)
  try:
    let version = schemaVersion(result)
    if version notin [0, SchemaVersion]:
      raise newException(SqliteError, path & " has database version " & $version & ", this program needs " & $SchemaVersion)
    result.exec("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON")   # WAL + NORMAL: no fsync per commit (28 ms per mark-read), a power cut loses at most the last commits, not the file
    if version == 0:
      result.exec("BEGIN")
      try: result.exec(Schema & "PRAGMA user_version = " & $SchemaVersion & "; COMMIT")
      except SqliteError:
        result.exec("ROLLBACK")
        raise
    # a feed's newest stories without sorting all of them; outside Schema: databases of version 11 get it too
    result.exec("CREATE INDEX IF NOT EXISTS story_feed_published ON story (feed_id, published)")
    # stories announced by an alert (the ALERTS row in SOURCES); outside Schema for the same reason
    result.exec("CREATE TABLE IF NOT EXISTS alert_story (story_id INTEGER PRIMARY KEY REFERENCES story(id) ON DELETE CASCADE)")
  except CatchableError:
    close(result)
    raise
