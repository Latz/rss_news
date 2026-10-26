import std/unittest
import store, classify

proc item(guid, title: string, published: int64, body = ""): RawItem =
  RawItem(guid: guid, title: title, link: "https://x/" & guid, body: body, published: published)

suite "store":
  test "first import keeps only the newest releases pending":
    let db = openStore(":memory:")
    let app = db.addApp("https://x/feed", "Release notes from foo/bar")
    var items: seq[RawItem]
    for i in 1 .. 10: items.add item("g" & $i, "v1." & $i, int64(1000 + i))
    check db.storeItems(app, items) == 10
    check db.pendingCount == 3
    check db.pendingReleases[0].title == "v1.10"
    check db.listApps[0].name == "foo/bar"

  test "later fetches add everything as pending, duplicates are ignored":
    let db = openStore(":memory:")
    let app = db.addApp("https://x/feed", "")
    discard db.storeItems(app, @[item("a", "v1", 100)])
    db.markAllSeen()
    check db.pendingCount == 0
    check db.storeItems(app, @[item("a", "v1", 100), item("b", "v2", 200), item("c", "v3", 300)]) == 2
    check db.pendingCount == 2

  test "same link under another guid is not stored twice":
    let db = openStore(":memory:")
    let app = db.addApp("https://x/feed", "x")
    discard db.storeItems(app, @[RawItem(guid: "1", title: "v1", link: "https://x/v1", published: 5)])
    check db.storeItems(app, @[RawItem(guid: "2", title: "v1", link: "https://x/v1", published: 5)]) == 0

  test "classification is stored, body is stripped":
    let db = openStore(":memory:")
    let app = db.addApp("u", "n")
    discard db.storeItems(app, @[item("g", "v2.0.0", 10, "<p>Fixes <b>CVE-2025-1</b> and adds a feature</p>")])
    let release = db.pendingReleases[0]
    check release.tags == {tgSecurity, tgFeature, tgBugfix}
    check release.body == "Fixes CVE-2025-1 and adds a feature"
    check release.version == "v2.0.0"

  test "disabled apps are hidden; markSeen; prune keeps pending":
    let db = openStore(":memory:")
    let first = db.addApp("u1", "one")
    let second = db.addApp("u2", "two")
    discard db.storeItems(first, @[item("x", "v1", 10)])
    discard db.storeItems(second, @[item("y", "v1", 10)])
    check db.pendingCount == 2
    db.setAppEnabled(second, false)
    check db.pendingCount == 1
    db.markSeen(db.pendingReleases[0].id)
    check db.pendingCount == 0
    db.prune(30)                        # the seen one is older than 30 days (published = 1970)
    check db.recentReleases.len == 0
    db.setAppEnabled(second, true)
    db.prune(30)
    check db.pendingCount == 1          # pending releases survive pruning
