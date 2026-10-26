import unittest2
import ../[db, defaults, scene]

const AllFeeds = DefaultFeeds.len + NewspaperFeeds.len + SectionFeeds.len

suite "Datenbank":
  test "Migration ist idempotent":
    let db = openDb(":memory:")
    check db.schemaVersion() == 0
    db.migrate()
    check db.schemaVersion() == Migrations.len
    db.migrate()
    check db.scalarInt("SELECT COUNT(*) FROM schema_version") == Migrations.len
    db.close()

  test "Standard-Feeds und Parameter":
    let db = openDb(":memory:")
    db.migrate()
    seedDefaultFeeds(db)
    check db.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    db.exec("DELETE FROM feeds WHERE title = 'FAZ'")
    seedDefaultFeeds(db)  # zweiter Aufruf aendert nichts, ein geloeschter Feed bleibt weg
    check db.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds - 1

  test "Bestehende Datenbank bekommt die Zeitungs-Feeds einmalig":
    let db = openDb(":memory:")
    db.migrate()
    for feed in DefaultFeeds:   # Stand vor den Zeitungen: nur die fuenf Standard-Feeds
      db.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", feed.url, feed.title)
    seedDefaultFeeds(db)
    check db.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    db.exec("DELETE FROM feeds WHERE title = 'taz'")
    seedDefaultFeeds(db)
    check db.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds - 1
    db.close()

  test "Datenbank mit Zeitungen (Version 1) bekommt nur die Rubrik-Feeds":
    let db = openDb(":memory:")
    db.migrate()
    for feed in DefaultFeeds: db.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", feed.url, feed.title)
    for feed in NewspaperFeeds: db.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", feed.url, feed.title)
    db.execScript("PRAGMA user_version = 1;")
    seedDefaultFeeds(db)
    check db.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    check db.scalarInt("PRAGMA user_version") == 2
    db.close()

  test "Artikel: Duplikate per GUID, Umlaute und Anfuehrungszeichen":
    let db = openDb(":memory:")
    db.migrate()
    db.exec("INSERT INTO feeds (url, title) VALUES ('http://x/f', 'X')")
    db.exec("INSERT INTO articles (feed_id, guid, title) VALUES (?, ?, ?)",
      1, "g1", "Überschrift mit 'Anführungszeichen'")
    db.exec("INSERT OR IGNORE INTO articles (feed_id, guid, title) VALUES (?, ?, ?)",
      1, "g1", "Duplikat")
    check db.changes() == 0
    check db.query("SELECT title FROM articles")[0][0] == "Überschrift mit 'Anführungszeichen'"
    db.close()

suite "Kamera":
  test "Zoom haelt den Ankerpunkt fest":
    let camera = initCamera(800, 600)
    let (wx, wy) = camera.screenToWorld(250, 130)
    let z = camera.zoomAt(2.0, 250, 130)
    let (sx, sy) = z.worldToScreen(wx, wy)
    check abs(sx - 250) < 0.001
    check abs(sy - 130) < 0.001
    check z.zoom == 2.0

  test "Zoom wird begrenzt":
    check initCamera(1, 1).zoomAt(1e6, 0, 0).zoom == MaxZoom

  test "Culling":
    let camera = initCamera(800, 600)
    check camera.visibleAt(0, 0, 3, 800, 600)
    check not camera.visibleAt(5000, 0, 3, 800, 600)
