## Artikel in die DB schreiben: gemeinsamer Weg fuer den eigenen Abruf und den feeddaemon.
## Beide liefern dieselbe GUID (Feed-GUID, sonst Link, sonst Titel), daher entstehen beim
## Wechsel zwischen Daemon und eigenem Abruf keine Duplikate (UNIQUE(feed_id, guid)).
import std/[strutils, tables, times]
import db, feeds, feedsdb, feedadapter, feedbackend

const DaemonAppId* = "myzel"

type
  LocalFeed = object
    id: int64
    url, title: string
    enabled: bool

proc nowUnix*(): int64 = getTime().toUnix

proc storeItems*(db: Db, feedId: string, items: seq[FeedItem]): int =
  ## Speichert Artikel (Duplikate per GUID ignoriert); liefert die Zahl neuer. Ein Artikel mit
  ## schon bekanntem Link (z. B. aus dem Haupt- und dem Rubrik-Feed derselben Zeitung) wird
  ## nicht noch einmal gespeichert.
  db.execScript("BEGIN;")
  try:
    for item in items:
      db.exec("""INSERT OR IGNORE INTO articles
        (feed_id, guid, title, link, summary, published, fetched)
        SELECT ?, ?, ?, ?, ?, ?, ?
        WHERE ? = '' OR NOT EXISTS (SELECT 1 FROM articles WHERE link = ?)""",
        feedId, item.guid, item.title, item.link, item.summary,
        (if item.published > 0: item.published else: nowUnix()), nowUnix(), item.link, item.link)
      result += db.changes()
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc toItem*(row: DbArticle): FeedItem =
  ## Zeile aus der feeds.db des Daemons -> Artikel. GUID wie im eigenen Abruf (`feeds.toItem`).
  result = FeedItem(guid: row.guid, title: row.title, link: row.url, summary: row.summary,
    published: if row.publishedAt > 0: row.publishedAt else: row.fetchedAt)
  if result.guid.len == 0: result.guid = result.link
  if result.guid.len == 0: result.guid = result.title

proc feedIdFor(db: Db, url, title: string): string =
  ## ID des Feeds mit dieser URL; ein nur dem Daemon bekannter Feed wird angelegt.
  db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, ?)", url, title)
  db.exec("UPDATE feeds SET title = ? WHERE url = ? AND COALESCE(title, '') = ''", title, url)
  db.query("SELECT id FROM feeds WHERE url = ?", url)[0][0]

proc ingestDaemonRows*(db: Db, rows: seq[DbArticle]): int =
  ## Schreibt die vom Daemon gelieferten Zeilen je Feed in die DB; liefert die Zahl neuer Artikel.
  var byFeed = initOrderedTable[string, tuple[title: string, items: seq[FeedItem]]]()
  for row in rows:
    if row.url.len == 0 or row.title.len == 0: continue
    var entry = byFeed.getOrDefault(row.feedUrl)
    if entry.title.len == 0: entry.title = row.feedTitle
    entry.items.add toItem(row)
    byFeed[row.feedUrl] = entry
  for url, entry in byFeed:
    if url.len == 0: continue
    result += storeItems(db, feedIdFor(db, url, entry.title), entry.items)

proc feedEntries*(db: Db): seq[FeedEntry] =
  ## Die Feed-Liste der DB in der Form, die der feeddaemon-Link erwartet.
  for row in db.query("SELECT url, COALESCE(title, ''), enabled FROM feeds ORDER BY id"):
    result.add FeedEntry(url: row[0], name: row[1], enabled: row[2] == "1")

proc adoptDaemonFeeds*(db: Db, list: seq[FeedEntry]): bool =
  ## Die Liste des Daemons ist im Daemonmodus massgeblich: unbekannte aktive Feeds werden
  ## angelegt, nicht mehr gefuehrte Feeds deaktiviert (nie geloescht: Artikel bleiben).
  ## True, wenn sich etwas geaendert hat.
  var local: seq[LocalFeed]
  for row in db.query("SELECT id, url, COALESCE(title, ''), enabled FROM feeds ORDER BY id"):
    local.add LocalFeed(id: parseBiggestInt(row[0]), url: row[1], title: row[2], enabled: row[3] == "1")
  let before = local
  result = adoptFeedList(local, list,
    urlOf = proc (localFeed: LocalFeed): string = localFeed.url,
    isEnabled = proc (localFeed: LocalFeed): bool = localFeed.enabled,
    setEnabled = proc (localFeed: var LocalFeed, enabled: bool) = localFeed.enabled = enabled,
    make = proc (url, name: string): LocalFeed = LocalFeed(url: url, title: name, enabled: true),
    fillName = proc (localFeed: var LocalFeed, name: string): bool =
      if localFeed.title.len == 0: localFeed.title = name; true else: false)
  if not result: return
  for localFeed in local:
    if localFeed.id == 0:
      db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, ?)", localFeed.url, localFeed.title)
    else:
      for feed in before:
        if feed.id == localFeed.id and (feed.enabled != localFeed.enabled or feed.title != localFeed.title):
          db.exec("UPDATE feeds SET enabled = ?, title = ? WHERE id = ?", localFeed.enabled, localFeed.title, localFeed.id)
