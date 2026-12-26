## The database schema and its version.
##
## Input:  none, constants only.
## Output: SchemaVersion and Schema, the SQL that creates the tables, indexes and triggers.

const
  SchemaVersion* = 11
  Schema* = """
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
