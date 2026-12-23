## SQLite store of the FeedMatrix: folders, feeds, stories.
import std/[os, strutils]
import sqlite
export sqlite

const
  SchemaVersion = 11
  Schema = """
  CREATE TABLE folder (
    id INTEGER PRIMARY KEY, name TEXT NOT NULL, parent INTEGER REFERENCES folder(id));
  CREATE INDEX folder_parent ON folder (parent);
  -- Folders nest without a depth limit (adjacency list). No ON DELETE CASCADE on `parent`: SQLite caps nested cascade
  -- actions (measured: < 200 levels), so a deep subtree is removed by deleteFolder in one statement.
  -- Name unique per parent; a move must not create a cycle.
  CREATE UNIQUE INDEX folder_name ON folder (coalesce(parent, 0), name);
  CREATE TRIGGER folder_no_cycle BEFORE UPDATE OF parent ON folder WHEN new.parent IS NOT NULL BEGIN
    SELECT RAISE(ABORT, 'folder cycle') WHERE new.parent = new.id OR new.parent IN (
      WITH RECURSIVE sub(id) AS (SELECT id FROM folder WHERE parent = new.id
                                 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id)
      SELECT id FROM sub);
  END;

  -- rank: how much the feed is used (clicks, reading time), halved every 14 days; rank_at = when it was last updated
  -- images: the reading pane shows the feed's pictures; view: what it shows of the stories (queries.ReadView), 0 = the settings' default
  -- fetched_by: who fetched at last_fetch: 'feedmatrix' (the own fetcher), 'daemon' (the feed daemon's last try), '' = unknown
  CREATE TABLE feed (
    id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '',
    folder_id INTEGER REFERENCES folder(id) ON DELETE SET NULL,
    etag TEXT NOT NULL DEFAULT '', last_fetch INTEGER NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '',
    rank REAL NOT NULL DEFAULT 0, rank_at INTEGER NOT NULL DEFAULT 0, images INTEGER NOT NULL DEFAULT 0,
    view INTEGER NOT NULL DEFAULT 0, fetched_by TEXT NOT NULL DEFAULT '');

  -- image_url: the feed's own picture of the story (enclosure / media:* / first <img>, http(s) only); thumb_url: a smaller
  -- variant for thumbnails ('' = use image_url); later: when it was put on the READ LATER list (unix seconds, 0 = not on it)
  CREATE TABLE story (
    id INTEGER PRIMARY KEY, feed_id INTEGER NOT NULL REFERENCES feed(id) ON DELETE CASCADE,
    guid_key TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '',
    url TEXT NOT NULL DEFAULT '', published INTEGER NOT NULL DEFAULT 0,
    html TEXT NOT NULL DEFAULT '', text TEXT NOT NULL DEFAULT '',
    read INTEGER NOT NULL DEFAULT 0, starred INTEGER NOT NULL DEFAULT 0,
    image_url TEXT NOT NULL DEFAULT '', thumb_url TEXT NOT NULL DEFAULT '', later INTEGER NOT NULL DEFAULT 0,
    UNIQUE (feed_id, guid_key));
  CREATE INDEX story_feed_unread ON story (feed_id, read, published);
  CREATE INDEX story_published ON story (published);
  CREATE INDEX story_starred ON story (published) WHERE starred = 1;
  CREATE INDEX story_later ON story (later) WHERE later > 0;

  -- Full-text search: external-content FTS5 index over story, kept in sync by triggers.
  CREATE VIRTUAL TABLE story_fts USING fts5(
    title, author, text, content='story', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
  CREATE TRIGGER story_ai AFTER INSERT ON story BEGIN
    INSERT INTO story_fts (rowid, title, author, text) VALUES (new.id, new.title, new.author, new.text);
  END;
  CREATE TRIGGER story_ad AFTER DELETE ON story BEGIN
    INSERT INTO story_fts (story_fts, rowid, title, author, text) VALUES ('delete', old.id, old.title, old.author, old.text);
  END;
  CREATE TRIGGER story_au AFTER UPDATE OF title, author, text ON story BEGIN
    INSERT INTO story_fts (story_fts, rowid, title, author, text) VALUES ('delete', old.id, old.title, old.author, old.text);
    INSERT INTO story_fts (rowid, title, author, text) VALUES (new.id, new.title, new.author, new.text);
  END;
  """

proc schemaVersion*(db: PDb): int =
  let st = db.prepare("PRAGMA user_version")
  defer: finalize(st)
  if st.step(): int(st.colInt(0)) else: 0

proc openStore*(path: string): PDb =
  ## Opens the database, a new one gets the schema. One of an earlier version is refused and left as it is.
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
  except CatchableError:
    close(result)
    raise

proc addFolder*(db: PDb, name: string, parent = 0'i64): int64 =
  let st = db.prepare("INSERT INTO folder (name, parent) VALUES (?1, nullif(?2, 0))")
  defer: finalize(st)
  st.bindText(1, name); st.bindInt(2, parent)
  discard st.step()
  db.lastRowId()

proc addFeed*(db: PDb, url: string, title = "", folderId = 0'i64): int64 =
  ## Returns the id of the feed, also when the url exists already (folder and title stay as they are).
  let st = db.prepare("INSERT OR IGNORE INTO feed (url, title, folder_id) VALUES (?1, ?2, nullif(?3, 0))")
  defer: finalize(st)
  st.bindText(1, url); st.bindText(2, title); st.bindInt(3, folderId)
  discard st.step()
  if db.changes() > 0: return db.lastRowId()
  let q = db.prepare("SELECT id FROM feed WHERE url = ?1")
  defer: finalize(q)
  q.bindText(1, url)
  if q.step(): q.colInt(0) else: 0

proc searchStories*(db: PDb, query: string, limit = 100): seq[int64] =
  ## Story ids matching all words of `query` (prefix match on the last word), best match first.
  var terms: seq[string]
  for w in query.splitWhitespace():
    terms.add('"' & w.replace("\"", "\"\"") & '"')
  if terms.len == 0: return
  terms[^1].add('*')
  let st = db.prepare("SELECT rowid FROM story_fts WHERE story_fts MATCH ?1 ORDER BY rank LIMIT ?2")
  defer: finalize(st)
  st.bindText(1, terms.join(" ")); st.bindInt(2, limit)
  while st.step(): result.add st.colInt(0)

proc deleteFolder*(db: PDb, id: int64) =
  ## Deletes the folder with all its subfolders at any depth; feeds inside stay, without a folder.
  db.exec("""WITH RECURSIVE sub(id) AS (SELECT """ & $id & """ UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id)
             DELETE FROM folder WHERE id IN (SELECT id FROM sub)""")
