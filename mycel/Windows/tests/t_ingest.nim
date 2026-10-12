## Artikel aus dem eigenen Abruf und aus dem Daemon landen ohne Duplikate in derselben DB;
## die Feed-Liste des Daemons wird uebernommen.
import std/[os, unittest]
import feedsdb, feedbackend
import ../[db, feeds, ingest]

proc freshDb(): Db =
  let path = getTempDir() / ("myzel_ingest_" & $getCurrentProcessId() & ".db")
  removeFile(path)
  result = openDb(path)
  result.migrate()

suite "Ingest":
  let d = freshDb()

  test "Daemon-Zeile und eigener Abruf ergeben denselben Artikel":
    d.exec("INSERT INTO feeds (url, title) VALUES ('http://a/feed', 'A')")
    let fid = d.query("SELECT id FROM feeds")[0][0]
    check storeItems(d, fid, @[FeedItem(guid: "g1", title: "Eins", link: "http://a/1", published: 100)]) == 1
    let rows = @[
      DbArticle(feedUrl: "http://a/feed", feedTitle: "A", title: "Eins", url: "http://a/1", guid: "g1", publishedAt: 100),
      DbArticle(feedUrl: "http://a/feed", feedTitle: "A", title: "Zwei", url: "http://a/2", guid: "", publishedAt: 0, fetchedAt: 200)]
    check ingestDaemonRows(d, rows) == 1       # g1 ist schon da, nur "Zwei" ist neu
    check ingestDaemonRows(d, rows) == 0       # zweiter Durchlauf: nichts Neues
    check d.scalarInt("SELECT COUNT(*) FROM articles") == 2
    check d.query("SELECT guid FROM articles WHERE title = 'Zwei'")[0][0] == "http://a/2"  # GUID-Fallback: Link
    check d.scalarInt("SELECT published FROM articles WHERE title = 'Zwei'") == 200      # kein pubDate: fetched_at

  test "Unbekannter Feed des Daemons wird angelegt, Zeilen ohne Titel/URL entfallen":
    let rows = @[
      DbArticle(feedUrl: "http://b/feed", feedTitle: "B", title: "Bee", url: "http://b/1", guid: "b1", publishedAt: 5),
      DbArticle(feedUrl: "http://b/feed", feedTitle: "B", title: "", url: "http://b/2", guid: "b2"),
      DbArticle(feedUrl: "http://b/feed", feedTitle: "B", title: "Ohne URL", url: "", guid: "b3")]
    check ingestDaemonRows(d, rows) == 1
    check d.query("SELECT title FROM feeds WHERE url = 'http://b/feed'")[0][0] == "B"

  test "Feed-Liste: Daemon-Liste ist massgeblich, nichts wird geloescht":
    check feedEntries(d).len == 2
    check not adoptDaemonFeeds(d, feedEntries(d))      # gleiche Liste: keine Aenderung
    check adoptDaemonFeeds(d, @[FeedEntry(url: "http://a/feed", name: "A", enabled: true),
      FeedEntry(url: "http://c/feed", name: "C", enabled: true)])
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == 3                       # c neu
    check d.scalarInt("SELECT enabled FROM feeds WHERE url = 'http://b/feed'") == 0  # b abgeschaltet
    check d.scalarInt("SELECT COUNT(*) FROM articles WHERE title = 'Bee'") == 1      # Artikel bleiben
  close(d)
