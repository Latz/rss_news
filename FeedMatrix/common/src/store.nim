## SQLite store of the FeedMatrix: folders, feeds, stories, classifiers. Schema changes go into `Migrations`.
import std/[os, strutils, times]
import sqlite
export sqlite

const Migrations = [
  """
  CREATE TABLE folder (
    id INTEGER PRIMARY KEY, name TEXT NOT NULL, parent INTEGER REFERENCES folder(id) ON DELETE CASCADE);
  CREATE TABLE feed (
    id INTEGER PRIMARY KEY, url TEXT NOT NULL UNIQUE, title TEXT NOT NULL DEFAULT '',
    folder_id INTEGER REFERENCES folder(id) ON DELETE SET NULL,
    etag TEXT NOT NULL DEFAULT '', last_fetch INTEGER NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '');
  CREATE TABLE story (
    id INTEGER PRIMARY KEY, feed_id INTEGER NOT NULL REFERENCES feed(id) ON DELETE CASCADE,
    guid_key TEXT NOT NULL, title TEXT NOT NULL DEFAULT '', author TEXT NOT NULL DEFAULT '',
    url TEXT NOT NULL DEFAULT '', published INTEGER NOT NULL DEFAULT 0,
    html TEXT NOT NULL DEFAULT '', text TEXT NOT NULL DEFAULT '',
    read INTEGER NOT NULL DEFAULT 0, starred INTEGER NOT NULL DEFAULT 0,
    UNIQUE (feed_id, guid_key));
  CREATE INDEX story_feed_unread ON story (feed_id, read, published);
  CREATE INDEX story_published ON story (published);
  -- Intelligence trainer (logic comes later): kind is author|tag|title|feed
  CREATE TABLE classifier (
    kind TEXT NOT NULL, value TEXT NOT NULL, feed_id INTEGER NOT NULL DEFAULT 0, score INTEGER NOT NULL,
    PRIMARY KEY (kind, value, feed_id));
  """,
  # Full-text search: external-content FTS5 index over story, kept in sync by triggers.
  """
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
  """,
  # Folders nest without a depth limit (adjacency list). The table is rebuilt without ON DELETE CASCADE on `parent`: SQLite
  # caps nested cascade actions (measured: < 200 levels), so a deep subtree is removed by deleteFolder in one statement.
  # Name unique per parent; a move must not create a cycle. Runs with foreign keys off (see openStore); no table renames.
  """
  CREATE TEMP TABLE folder_tmp AS SELECT id, name, parent FROM folder;
  DROP TABLE folder;
  CREATE TABLE folder (
    id INTEGER PRIMARY KEY, name TEXT NOT NULL, parent INTEGER REFERENCES folder(id));
  INSERT INTO folder (id, name, parent) SELECT id, name, parent FROM folder_tmp;
  DROP TABLE folder_tmp;
  CREATE INDEX folder_parent ON folder (parent);
  CREATE UNIQUE INDEX folder_name ON folder (coalesce(parent, 0), name);
  CREATE TRIGGER folder_no_cycle BEFORE UPDATE OF parent ON folder WHEN new.parent IS NOT NULL BEGIN
    SELECT RAISE(ABORT, 'folder cycle') WHERE new.parent = new.id OR new.parent IN (
      WITH RECURSIVE sub(id) AS (SELECT id FROM folder WHERE parent = new.id
                                 UNION SELECT f.id FROM folder f JOIN sub ON f.parent = sub.id)
      SELECT id FROM sub);
  END;
  """,
  # The feed's own picture of a story (enclosure / media:* / first <img>, http(s) only) and a smaller variant of it
  # for thumbnails ('' = use image_url): thumbnails without loading the page.
  """
  ALTER TABLE story ADD COLUMN image_url TEXT NOT NULL DEFAULT '';
  ALTER TABLE story ADD COLUMN thumb_url TEXT NOT NULL DEFAULT '';
  """,
  # starred count and the STARRED view without scanning every story
  """
  CREATE INDEX story_starred ON story (published) WHERE starred = 1;
  """,
  # how much a feed is used (clicks, reading time), halved every 14 days; rank_at = when rank was last updated
  """
  ALTER TABLE feed ADD COLUMN rank REAL NOT NULL DEFAULT 0;
  ALTER TABLE feed ADD COLUMN rank_at INTEGER NOT NULL DEFAULT 0;
  """,
  # the reading pane shows the feed's pictures (lead picture and those in the page text); off unless switched on
  """
  ALTER TABLE feed ADD COLUMN images INTEGER NOT NULL DEFAULT 0;
  """,
  # what the reading pane shows of the feed's stories (queries.ReadView): 0 = the default of the settings
  """
  ALTER TABLE feed ADD COLUMN view INTEGER NOT NULL DEFAULT 0;
  """,
  # read later: when the story was put on the list (unix seconds, 0 = not on it); the READ LATER view is in this order
  """
  ALTER TABLE story ADD COLUMN later INTEGER NOT NULL DEFAULT 0;
  CREATE INDEX story_later ON story (later) WHERE later > 0;
  """,
  # who fetched the feed at last_fetch: 'feedmatrix' (the own fetcher), 'daemon' (the feed daemon's last try), '' = unknown
  """
  ALTER TABLE feed ADD COLUMN fetched_by TEXT NOT NULL DEFAULT '';
  """,
  # stories without a title are named by their date (as ingest does for new ones): done in nameUntitled, winsqlite3 has no localtime
  """
  SELECT 1;
  """]

const NameUntitledAt = 10   ## the migration index that runs nameUntitled

proc nameUntitled(db: PDb) =
  ## The fetch date was stored as `published` for undated stories.
  let find = db.prepare("SELECT id, published FROM story WHERE trim(title) = ''")
  let upd = db.prepare("UPDATE story SET title = ?2 WHERE id = ?1")
  defer: finalize(find); finalize(upd)
  var rows: seq[(int64, int64)]
  while find.step(): rows.add (find.colInt(0), find.colInt(1))
  for (id, stamp) in rows:
    upd.reset(); upd.bindInt(1, id); upd.bindText(2, fromUnix(stamp).local.format("yyyy-MM-dd HH:mm")); discard upd.step()

proc schemaVersion*(db: PDb): int =
  let st = db.prepare("PRAGMA user_version")
  defer: finalize(st)
  if st.step(): int(st.colInt(0)) else: 0

proc openStore*(path: string): PDb =
  ## Opens (creates) the database and brings the schema up to date; each migration runs in one transaction.
  createDir(parentDir(path))
  result = openDb(path)
  try:
    result.exec("PRAGMA foreign_keys = OFF; PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL")   # WAL + NORMAL: no fsync per commit (28 ms per mark-read), a power cut loses at most the last commits, not the file   # off while migrating: a migration may rebuild a table
    for v in schemaVersion(result) ..< Migrations.len:
      result.exec("BEGIN")
      try:
        result.exec(Migrations[v])
        if v == NameUntitledAt: result.nameUntitled()
        result.exec("PRAGMA user_version = " & $(v + 1))
        result.exec("COMMIT")
      except SqliteError:
        result.exec("ROLLBACK")
        raise
    result.exec("PRAGMA foreign_keys = ON")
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
