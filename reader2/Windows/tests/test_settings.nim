import std/[os, tables, strutils]
import unittest2
import feedcore/feedrules
import feedbackend
import store/store, queries/queries, settings

suite "settings":
  let dir = getTempDir() / ("reader2_settings_" & $getCurrentProcessId())
  createDir(dir)
  defer: removeDir(dir)

  test "defaults, then a round trip that keeps unknown keys and encrypts the token":
    check loadDaemonSettings(dir).setting == dsAuto
    writeFile(dir / "settings.txt", "future=1\nfeedDaemon=never\n")
    check loadDaemonSettings(dir).setting == dsNever        # the old hand-written switch still works
    saveDaemonSettings(dir, DaemonSettings(setting: dsRemote, url: "server:8765/rpc/", token: "secret", insecure: true))
    let back = loadDaemonSettings(dir)
    check back == DaemonSettings(setting: dsRemote, url: "http://server:8765", token: "secret", insecure: true)
    check readSettings(dir)["future"] == "1"
    check readSettings(dir)["daemonToken"] != "secret"

  test "look: defaults, round trip, broken values fall back, out-of-range values clamped":
    writeFile(dir / "settings.txt", "showImages=0\n")
    var look = loadLook(dir)
    check not look.showImages and look.pageText and look.layout == lyColumns and look.fonts == [NormalFont, NormalFont, NormalFont]
    look = LookSettings(showImages: true, pageText: false, layout: lyMagazine, lineSpacing: 160, density: 1,
                        fonts: [ColumnFont(font: "Verdana", size: 14), ColumnFont(font: "Calibri", size: 18),
                                ColumnFont(font: "Georgia", size: 20)])
    saveLook(dir, look)
    check loadLook(dir) == look
    check readSettings(dir)["storiesFont"] == "Calibri" and readSettings(dir)["readingSize"] == "20"
    writeFile(dir / "settings.txt", "layout=cards\nreadingFont=Comic\nreadingSize=x\nsourcesSize=99\nlineSpacing=900\n")
    check loadLook(dir) == LookSettings(showImages: true, pageText: true, layout: lyColumns, lineSpacing: LineSpacings.b, density: 1,   # not saved, stays the default
                                        fonts: [ColumnFont(font: "Segoe UI", size: FontSizes.b), NormalFont, NormalFont])
    check fontFile("Georgia").endsWith("georgia.ttf") and fontFile("nope").endsWith("segoeui.ttf")
    check "Segoe UI" in availableFonts()

  test "feed rows: added, renamed, deleted or switched off feeds removed":
    let path = dir / "r.db"
    let db = openStore(path)
    defer: close(db)
    discard db.addFeed("https://a.example/rss", "A")
    let b = db.addFeed("https://b.example/rss", "B")
    discard db.addFeed("https://c.example/rss", "C")
    db.exec("INSERT INTO story (feed_id, guid_key) VALUES (" & $b & ", 'x')")
    db.applyFeedRows(@[FeedRow(url: "https://a.example/rss", name: "A2", enabled: true),
                       FeedRow(url: "https://c.example/rss", name: "C", enabled: false),
                       FeedRow(url: "https://d.example/rss", name: "D", enabled: true)])
    var titles: seq[string]
    for f in db.feedInfos(): titles.add f.title
    check titles.len == 2 and "A2" in titles and "D" in titles
    let st = db.prepare("SELECT count(*) FROM story")
    defer: finalize(st)
    check st.step() and st.colInt(0) == 0
