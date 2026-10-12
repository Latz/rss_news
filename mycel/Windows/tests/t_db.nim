import std/unittest
import ../[db, defaults, scene]

const AllFeeds = DefaultFeeds.len + NewspaperFeeds.len + SectionFeeds.len

suite "Datenbank":
  test "Migration ist idempotent":
    let d = openDb(":memory:")
    check d.schemaVersion() == 0
    d.migrate()
    check d.schemaVersion() == Migrations.len
    d.migrate()
    check d.scalarInt("SELECT COUNT(*) FROM schema_version") == Migrations.len
    d.close()

  test "Standard-Feeds und Parameter":
    let d = openDb(":memory:")
    d.migrate()
    seedDefaultFeeds(d)
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    d.exec("DELETE FROM feeds WHERE title = 'FAZ'")
    seedDefaultFeeds(d)  # zweiter Aufruf aendert nichts, ein geloeschter Feed bleibt weg
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds - 1

  test "Bestehende Datenbank bekommt die Zeitungs-Feeds einmalig":
    let d = openDb(":memory:")
    d.migrate()
    for f in DefaultFeeds:   # Stand vor den Zeitungen: nur die fuenf Standard-Feeds
      d.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", f.url, f.title)
    seedDefaultFeeds(d)
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    d.exec("DELETE FROM feeds WHERE title = 'taz'")
    seedDefaultFeeds(d)
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds - 1
    d.close()

  test "Datenbank mit Zeitungen (Version 1) bekommt nur die Rubrik-Feeds":
    let d = openDb(":memory:")
    d.migrate()
    for f in DefaultFeeds: d.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", f.url, f.title)
    for f in NewspaperFeeds: d.exec("INSERT INTO feeds (url, title) VALUES (?, ?)", f.url, f.title)
    d.execScript("PRAGMA user_version = 1;")
    seedDefaultFeeds(d)
    check d.scalarInt("SELECT COUNT(*) FROM feeds") == AllFeeds
    check d.scalarInt("PRAGMA user_version") == 2
    d.close()

  test "Artikel: Duplikate per GUID, Umlaute und Anfuehrungszeichen":
    let d = openDb(":memory:")
    d.migrate()
    d.exec("INSERT INTO feeds (url, title) VALUES ('http://x/f', 'X')")
    d.exec("INSERT INTO articles (feed_id, guid, title) VALUES (?, ?, ?)",
      1, "g1", "Überschrift mit 'Anführungszeichen'")
    d.exec("INSERT OR IGNORE INTO articles (feed_id, guid, title) VALUES (?, ?, ?)",
      1, "g1", "Duplikat")
    check d.changes() == 0
    check d.query("SELECT title FROM articles")[0][0] == "Überschrift mit 'Anführungszeichen'"
    d.close()

suite "Kamera":
  test "Zoom haelt den Ankerpunkt fest":
    let c = initCamera(800, 600)
    let (wx, wy) = c.screenToWorld(250, 130)
    let z = c.zoomAt(2.0, 250, 130)
    let (sx, sy) = z.worldToScreen(wx, wy)
    check abs(sx - 250) < 0.001
    check abs(sy - 130) < 0.001
    check z.zoom == 2.0

  test "Zoom wird begrenzt":
    check initCamera(1, 1).zoomAt(1e6, 0, 0).zoom == MaxZoom

  test "Culling":
    let c = initCamera(800, 600)
    check c.visibleAt(0, 0, 3, 800, 600)
    check not c.visibleAt(5000, 0, 3, 800, 600)
