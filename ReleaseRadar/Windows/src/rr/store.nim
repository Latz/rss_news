## The tracked apps (release feeds) and their releases, in ReleaseRadar's own SQLite database.
## A release is "pending" until the user has looked at it in the drawer.
import std/[algorithm, strutils, times]
import db, classify, links
export db.Db, db.DbError, db.openDb, db.close

type
  App* = object
    id*: int64
    url*, name*: string
    enabled*: bool
    releases*, pending*: int

  Release* = object
    id*, appId*: int64
    appName*, title*, link*, body*, version*: string
    tags*: TagSet
    published*: int64
    seen*: bool

  RawItem* = object
    ## What both sources (own fetch, daemon rows) hand over.
    guid*, title*, link*, body*: string
    published*: int64            ## Unix time, 0 = unknown (the fetch time is used)

const
  FirstImportPending = 3          ## a newly added app marks only its newest N releases as pending
  MaxBodyChars = 6000
  Schema = """
    CREATE TABLE IF NOT EXISTS apps (
      id INTEGER PRIMARY KEY,
      url TEXT NOT NULL UNIQUE,
      name TEXT NOT NULL DEFAULT '',
      enabled INTEGER NOT NULL DEFAULT 1
    );
    CREATE TABLE IF NOT EXISTS releases (
      id INTEGER PRIMARY KEY,
      app_id INTEGER NOT NULL REFERENCES apps(id) ON DELETE CASCADE,
      guid TEXT NOT NULL,
      title TEXT NOT NULL,
      link TEXT NOT NULL DEFAULT '',
      body TEXT NOT NULL DEFAULT '',
      version TEXT NOT NULL DEFAULT '',
      tags INTEGER NOT NULL DEFAULT 0,
      published INTEGER NOT NULL,
      fetched INTEGER NOT NULL,
      seen INTEGER NOT NULL DEFAULT 0,
      UNIQUE (app_id, guid)
    );
    CREATE INDEX IF NOT EXISTS releases_seen ON releases(seen, published);
    CREATE INDEX IF NOT EXISTS releases_link ON releases(link);
  """

proc nowUnix*(): int64 = getTime().toUnix

proc openStore*(path: string): Db =
  result = openDb(path)
  result.execScript(Schema)

func cleanAppName*(title: string): string =
  ## "Release notes from nim-lang/Nim" (GitHub) -> "nim-lang/Nim"; "Tags from x" likewise.
  result = title.strip
  for prefix in ["Release notes from ", "Tags from ", "Recent Commits to "]:
    if result.startsWith(prefix): return result[prefix.len .. ^1].strip

func displayName*(url, name: string): string =
  ## A name the user gave stays as it is. A feed title with boilerplate ("Release notes from terminal") or no
  ## name at all becomes "owner/repo" when the URL is a GitHub/GitLab feed, else the cleaned title.
  let clean = cleanAppName(name)
  let repo = repoName(url)
  if repo.len > 0 and (name.strip.len == 0 or clean != name.strip): repo else: clean

proc addApp*(db: Db, url, name: string): int64 =
  ## Id of the app with this URL; created if new, name filled in if it had none.
  let shown = displayName(url, name)
  db.exec("INSERT OR IGNORE INTO apps (url, name) VALUES (?, ?)", url, shown)
  db.exec("UPDATE apps SET name = ? WHERE url = ? AND name = ''", shown, url)
  db.scalarInt("SELECT id FROM apps WHERE url = ?", url)

proc setAppEnabled*(db: Db, id: int64, enabled: bool) =
  db.exec("UPDATE apps SET enabled = ? WHERE id = ?", enabled, id)

proc removeApp*(db: Db, id: int64) =
  db.exec("DELETE FROM apps WHERE id = ?", id)

proc listApps*(db: Db): seq[App] =
  for row in db.query("""SELECT a.id, a.url, a.name, a.enabled, COUNT(r.id),
                         COALESCE(SUM(CASE WHEN r.seen = 0 THEN 1 ELSE 0 END), 0)
                       FROM apps a LEFT JOIN releases r ON r.app_id = a.id
                       GROUP BY a.id ORDER BY lower(CASE WHEN a.name = '' THEN a.url ELSE a.name END)"""):
    result.add App(id: parseBiggestInt(row[0]), url: row[1], name: row[2], enabled: row[3] == "1",
                   releases: parseInt(row[4]), pending: parseInt(row[5]))

func appLabel*(app: App): string = (if app.name.len > 0: app.name else: app.url)

proc appId*(db: Db, url: string): int64 = db.scalarInt("SELECT id FROM apps WHERE url = ?", url)

proc storeItems*(db: Db, appId: int64, items: seq[RawItem]): int =
  ## Classifies and stores releases (duplicates by guid and by link are ignored); returns the number of new ones.
  ## An app without any release yet is being imported: only its newest few stay pending, so adding a feed with
  ## a long history does not flood the drawer.
  let first = db.scalarInt("SELECT COUNT(*) FROM releases WHERE app_id = ?", appId) == 0
  var order = items
  order.sort(proc (left, right: RawItem): int = cmp(right.published, left.published))
  let now = nowUnix()
  db.execScript("BEGIN;")
  try:
    var rank = 0
    for item in order:
      if item.title.len == 0: continue
      let guid = if item.guid.len > 0: item.guid elif item.link.len > 0: item.link else: item.title
      let body = stripHtml(item.body)
      let body2 = if body.len > MaxBodyChars: body[0 ..< MaxBodyChars] else: body
      let seen = first and rank >= FirstImportPending
      db.exec("""INSERT OR IGNORE INTO releases (app_id, guid, title, link, body, version, tags, published, fetched, seen)
                 SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
                 WHERE ? = '' OR NOT EXISTS (SELECT 1 FROM releases WHERE app_id = ? AND link = ?)""",
              appId, guid, item.title, item.link, body2, versionOf(item.title), toMask(classify(item.title, body2)),
              (if item.published > 0: item.published else: now), now, seen,
              item.link, appId, item.link)
      if db.changes() > 0:
        inc result
        inc rank
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc toRelease(row: Row): Release =
  Release(id: parseBiggestInt(row[0]), appId: parseBiggestInt(row[1]), appName: row[2], title: row[3], link: row[4],
          body: row[5], version: row[6], tags: fromMask(parseInt(row[7])), published: parseBiggestInt(row[8]), seen: row[9] == "1")

const SelectRelease = """SELECT r.id, r.app_id, CASE WHEN a.name = '' THEN a.url ELSE a.name END, r.title, r.link,
  r.body, r.version, r.tags, r.published, r.seen FROM releases r JOIN apps a ON a.id = r.app_id """

proc pendingReleases*(db: Db, limit = 200): seq[Release] =
  ## Unseen releases of enabled apps, newest first.
  for row in db.query(SelectRelease & "WHERE r.seen = 0 AND a.enabled = 1 ORDER BY r.published DESC, r.id DESC LIMIT ?",
                    limit):
    result.add toRelease(row)

proc recentReleases*(db: Db, limit = 200): seq[Release] =
  ## Newest releases, seen or not.
  for row in db.query(SelectRelease & "WHERE a.enabled = 1 ORDER BY r.published DESC, r.id DESC LIMIT ?", limit):
    result.add toRelease(row)

proc pendingCount*(db: Db): int =
  int(db.scalarInt("SELECT COUNT(*) FROM releases r JOIN apps a ON a.id = r.app_id WHERE r.seen = 0 AND a.enabled = 1"))

proc pendingSince*(db: Db, id: int64): seq[Release] =
  ## Unseen releases with an id above `id` (what arrived since a fetch began).
  for row in db.query(SelectRelease & "WHERE r.seen = 0 AND a.enabled = 1 AND r.id > ? ORDER BY r.id", id):
    result.add toRelease(row)

proc maxReleaseId*(db: Db): int64 = db.scalarInt("SELECT COALESCE(MAX(id), 0) FROM releases")

proc markSeen*(db: Db, id: int64) = db.exec("UPDATE releases SET seen = 1 WHERE id = ?", id)
proc markAllSeen*(db: Db) = db.exec("UPDATE releases SET seen = 1 WHERE seen = 0")

proc prune*(db: Db, keepDays: int) =
  ## Seen releases older than `keepDays` go; pending ones stay until looked at.
  db.exec("DELETE FROM releases WHERE seen = 1 AND published < ?", nowUnix() - keepDays.int64 * 86400)

proc previousLink*(db: Db, row: Release): string =
  ## Link of the release of the same app published right before `r` ("" if none): the base for a diff.
  let rows = db.query("SELECT link FROM releases WHERE app_id = ? AND (published < ? OR (published = ? AND id < ?)) " &
                      "ORDER BY published DESC, id DESC LIMIT 1", row.appId, row.published, row.published, row.id)
  if rows.len > 0: rows[0][0] else: ""
