import std/[sequtils, os, tables, sets]
import unittest2
import sqlite
import entitymesh/[store, model]

let now = 1_800_000_000'i64

proc addArticle(s: Store, id, title, text: string, ageDays: float) =
  let st = s.rawDb.prepare("INSERT INTO articles (id,title,teaser,content_clean,url,publisher_domain,published_at," &
    "pos_x,pos_y,created_at) VALUES (?1,?2,?3,'','http://x/' || ?1,'x.org',?4,0,0,?5)")
  st.bindText(1, id); st.bindText(2, title); st.bindText(3, text)
  st.bindInt(4, now - int64(ageDays * 86400)); st.bindInt(5, now)
  discard st.step()
  finalize(st)

proc index(snap: Snapshot, name: string): int =
  for i, n in snap.nodes:
    if n.name == name: return i
  -1

suite "store":
  test "analysis fills entities and edges, once per article":
    var s = openStore(":memory:")
    s.addArticle("a1", "Siemens acquires Rheinmetall", "Berlin approves.", 1)
    s.addArticle("a2", "Siemens and Rheinmetall meet in Berlin", "", 2)
    check s.hasUnprocessed(now)
    check s.analyze(now) == 2
    check not s.hasUnprocessed(now)
    check s.analyze(now) == 0
    check not s.hasUnprocessed(now)           # answered without the scan: no article was added
    s.addArticle("a3", "Siemens opens a plant", "", 0.5)
    check s.hasUnprocessed(now)               # a new article ends the shortcut
    check s.analyze(now) == 1
    check not s.hasUnprocessed(now)
    let snap = s.loadSnapshot(now)
    check snap.articles == 3
    let a = snap.index("Siemens")
    let b = snap.index("Rheinmetall")
    check a >= 0 and b >= 0
    check snap.nodes[a].mentions == 3
    check snap.nodes[a].lastSeen > snap.nodes[a].firstSeen
    let e = snap.edges.filterIt((it.a == int32(a) and it.b == int32(b)) or (it.a == int32(b) and it.b == int32(a)))
    check e.len == 1
    check e[0].kind == rkAcq                 # one article states the takeover
    check e[0].dir != 0
    s.close()

  test "weights decay with a 14 day half-life and old edges disappear":
    var s = openStore(":memory:")
    s.addArticle("n1", "Tesla meets Nvidia", "", 0)
    s.addArticle("n2", "Tesla meets Nvidia again", "", 0)
    s.addArticle("o1", "Google meets Amazon", "", 14)
    s.addArticle("o2", "Google meets Amazon again", "", 14)
    s.addArticle("x1", "Meta meets Intel", "", 100)
    s.addArticle("x2", "Meta meets Intel again", "", 100)
    discard s.analyze(now, maxBatches = 1000)
    # the 45-day window keeps the two 100-day-old articles out of the analysis
    let snap = s.loadSnapshot(now)
    check snap.index("Meta") < 0
    let fresh = snap.edges.filterIt(it.a == int32(snap.index("Tesla")) or it.b == int32(snap.index("Tesla")))[0].w
    let old = snap.edges.filterIt(it.a == int32(snap.index("Google")) or it.b == int32(snap.index("Google")))[0].w
    check abs(old / fresh - 0.5'f32) < 0.01
    # a month later the old pair has faded below the threshold, the fresh one has not
    let later = s.loadSnapshot(now + 60 * 86400)
    check later.index("Google") < 0

  test "one-off entities are filtered, node cap keeps the strongest":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 1)
    s.addArticle("a2", "Apple and Google meet again", "", 1)
    s.addArticle("a3", "Apple and Meta meet", "", 1)
    s.addArticle("a4", "Apple and Meta meet again", "", 1)
    s.addArticle("a5", "Apple and Intel meet", "", 1)
    discard s.analyze(now)
    check s.loadSnapshot(now).index("Intel") < 0         # mentioned once
    let capped = s.loadSnapshot(now, maxNodes = 2)
    check capped.nodes.len == 2
    check capped.index("Apple") >= 0
    check capped.edges.allIt(it.a < 2 and it.b < 2)

  test "rise: the last 48 h against the 14 days before":
    var s = openStore(":memory:")
    for k in 0 ..< 4: s.addArticle("n" & $k, "Tesla meets Nvidia " & $k, "", 0.5)      # Tesla: new and loud
    for k in 0 ..< 4: s.addArticle("o" & $k, "Google meets Amazon " & $k, "", 5 + k.float)  # Google: steady before
    s.addArticle("g", "Google meets Amazon today", "", 0.5)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now)
    check snap.nodes[snap.index("Tesla")].rise > 2
    check snap.nodes[snap.index("Google")].rise == 0         # one row in 48 h is below the minimum
    check riseOf(6, 0) == 3                                  # (6+3) / (0+3)
    check riseOf(11, 28) == 2                                # 28 over 14 days = 4 per 48 h: (11+3) / (4+3)
    check riseOf(1, 0) == 0

  test "incremental snapshots equal a snapshot built from scratch":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 3)
    s.addArticle("a2", "Apple and Google meet again", "", 3)
    discard s.analyze(now)
    discard s.loadSnapshot(now)                              # fills the edge cache
    s.addArticle("a3", "Apple and Meta meet", "", 1)
    s.addArticle("a4", "Apple and Meta meet again", "", 1)
    discard s.analyze(now)
    for t in [now + 120, now + 3 * 86400]:                   # new rows, then only time passing
      let inc = s.loadSnapshot(t)
      s.edges.fullAt = 0                                     # forget the cache: the next call scans everything
      let full = s.loadSnapshot(t)
      check inc.nodes.len == full.nodes.len
      check inc.edges.len == full.edges.len
      for i in 0 ..< full.nodes.len:
        check inc.nodes[i].name == full.nodes[i].name
        check abs(inc.nodes[i].strength - full.nodes[i].strength) < 1e-3
      for i in 0 ..< full.edges.len:
        check abs(inc.edges[i].w - full.edges[i].w) < 1e-3
        check inc.edges[i].first == full.edges[i].first
    let snap = s.loadSnapshot(now)
    let apple = int32(snap.index("Apple"))
    for e in snap.edges:                                     # the date of the oldest article of the pair
      if e.a == apple or e.b == apple:
        let other = snap.nodes[if e.a == apple: e.b else: e.a].name
        if other == "Google": check e.first == now - 3 * 86400
        if other == "Meta": check e.first == now - 86400
    s.close()

  test "headlines of an entity":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 3)
    s.addArticle("a2", "Apple and Meta meet", "", 1)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let h = s.headlines(snap.nodes[snap.index("Apple")].id)
    check h.len == 2
    check h[0].title == "Apple and Meta meet"             # newest first
    check h[0].url == "http://x/a2"

  test "sourcesOf counts the articles of an entity per outlet, biggest first":
    var s = openStore(":memory:")
    discard s.addArticles(@[
      NewArticle(title: "Apple and Google meet", url: "http://a.org/1", domain: "a.org", publishedAt: now - 3600),
      NewArticle(title: "Apple and Meta meet", url: "http://b.org/1", domain: "b.org", publishedAt: now - 3600),
      NewArticle(title: "Apple and Intel meet", url: "http://b.org/2", domain: "b.org", publishedAt: now - 3600),
      NewArticle(title: "Apple and Nvidia meet", url: "http://c.org/1", domain: "c.org", publishedAt: now - 3600)], now)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let src = s.sourcesOf(snap.nodes[snap.index("Apple")].id, limit = 2)
    check src.domains == @["b.org", "a.org"]                 # ties by name
    check src.counts == @[2'i32, 1]
    check src.total == 4

  test "articlesPerDay counts by age in whole days":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 0.2)
    s.addArticle("a2", "Apple and Meta meet", "", 0.5)
    s.addArticle("a3", "Apple and Intel meet", "", 3.5)
    s.addArticle("a4", "Apple and Nvidia meet", "", 90)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let d = s.articlesPerDay(snap.nodes[snap.index("Apple")].id, now, 60)
    check d.len == 60
    check d[0] == 2 and d[3] == 1
    check d[1] == 0 and d[2] == 0
    var total = 0
    for v in d: total += int(v)
    check total == 3                                       # the 90-day-old article is outside the 60 days

  test "hopArticle: the newest article joining two entities, and how many there are":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 3)
    s.addArticle("a2", "Apple and Google sign", "", 1)
    s.addArticle("a3", "Apple and Meta meet", "", 0.5)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let ap = snap.nodes[snap.index("Apple")].id
    let go = snap.nodes[snap.index("Google")].id
    let me = snap.nodes[snap.index("Meta")].id
    for (a, b) in [(ap, go), (go, ap)]:                    # either direction
      let (art, n) = s.hopArticle(a, b)
      check art.title == "Apple and Google sign"
      check art.url == "http://x/a2"
      check n == 2
    check s.hopArticle(go, me).article.title == ""
    check s.hopArticle(go, me).count == 0

  test "hopArticle: articles with the same timestamp - the choice is stable":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 1)
    s.addArticle("a2", "Apple and Google sign", "", 1)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let ap = snap.nodes[snap.index("Apple")].id
    let go = snap.nodes[snap.index("Google")].id
    let (art, n) = s.hopArticle(ap, go)
    check art.url == "http://x/a2"                         # larger id wins the tie
    check n == 2

  test "deleting an article cascades to its edges":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 1)
    discard s.analyze(now)
    check s.loadSnapshot(now, minMentions = 1).edges.len == 1
    s.rawDb.exec("DELETE FROM articles WHERE id = 'a1'")
    check s.loadSnapshot(now, minMentions = 1).edges.len == 0

  test "an existing file is reopened with its entities":
    let path = getTempDir() / "entitymesh_test_store.db"
    for suffix in ["", "-wal", "-shm"]: removeFile(path & suffix)
    block:
      var s = openStore(path)
      s.addArticle("a1", "Apple and Google meet", "", 1)
      s.addArticle("a2", "Apple and Google meet again", "", 1)
      discard s.analyze(now)
      s.close()
    var s = openStore(path)
    s.addArticle("a3", "Apple and Google meet once more", "", 1)
    check s.analyze(now) == 1
    let snap = s.loadSnapshot(now)
    check snap.nodes[snap.index("Apple")].mentions == 3
    s.close()
    for suffix in ["", "-wal", "-shm"]: removeFile(path & suffix)

suite "watch list":
  test "only typed relations after the star, once per row, seen moves on":
    var s = openStore(":memory:")
    s.addArticle("a1", "Siemens acquires Rheinmetall", "", 2)
    discard s.analyze(now)
    let snap = s.loadSnapshot(now, minMentions = 1)
    let siemens = snap.nodes[snap.index("Siemens")].id
    let rhein = snap.nodes[snap.index("Rheinmetall")].id
    s.setWatch(siemens, true)
    s.setWatch(rhein, true)
    check s.watchedIds().len == 2
    check s.watchEvents().len == 0                       # the takeover was there before the star
    s.addArticle("a2", "Siemens acquires Rheinmetall again", "", 1)
    s.addArticle("a3", "Siemens meets Rheinmetall", "", 1)   # plain co-occurrence: no event
    discard s.analyze(now)
    let ev = s.watchEvents()
    check ev.len == 1                                    # both ends watched: still one event
    check ev[0].kind == rkAcq and ev[0].aName == "Siemens" and ev[0].title == "Siemens acquires Rheinmetall again"
    check s.watchSeen() == 0
    s.setWatchSeen(ev[0].row)
    s.setWatchSeen(1)                                    # never moves back
    check s.watchSeen() == ev[0].row
    s.setWatch(siemens, false)
    s.setWatch(rhein, false)
    check s.watchEvents().len == 0
    s.close()

suite "authors":
  proc setAuthor(s: Store, id, author: string) =
    let st = s.rawDb.prepare("UPDATE articles SET author = ?2 WHERE id = ?1")
    st.bindText(1, id); st.bindText(2, author)
    discard st.step()
    finalize(st)

  test "the people of a byline write about the article's main entities, once per article":
    var s = openStore(":memory:")
    s.addArticle("a1", "Siemens acquires Rheinmetall", "Berlin approves.", 1)
    s.addArticle("a2", "Siemens and Rheinmetall meet", "", 1)
    s.setAuthor("a1", "Jane Doe and dpa")
    s.setAuthor("a2", "Jane Doe")
    discard s.analyze(now)
    check s.analyzeAuthors(now) == 2
    check s.analyzeAuthors(now) == 0                       # done once
    let without = s.loadSnapshot(now, minMentions = 1)
    check without.index("Jane Doe") < 0                     # authors stay out unless asked for
    let snap = s.loadSnapshot(now, minMentions = 1, withAuthors = true)
    let j = snap.index("Jane Doe")
    check j >= 0
    check snap.nodes[j].kind == etAuthor and snap.nodes[j].mentions == 2
    check snap.totalEntities == without.totalEntities       # authors are not counted as entities of the news
    var about: seq[string]
    for e in snap.edges:
      if e.a == int32(j) or e.b == int32(j):
        check e.kind == rkWrote
        check (e.dir == 1) == (e.a == int32(j))             # author -> topic
        about.add snap.nodes[if e.a == int32(j): e.b else: e.a].name
    check "Siemens" in about and "Rheinmetall" in about
    s.close()

  test "a byline that arrives later is stored and linked; backfill from feeds.db":
    var s = openStore(":memory:")
    discard s.addArticles(@[NewArticle(title: "Siemens and Rheinmetall meet", url: "http://x/b1", domain: "x",
                                       publishedAt: now - 3600)], now)
    discard s.analyze(now)
    check s.analyzeAuthors(now) == 0
    discard s.addArticles(@[NewArticle(title: "Siemens and Rheinmetall meet", url: "http://x/b1", domain: "x",
                                       author: "Anna Muster", publishedAt: now - 3600)], now)
    check s.analyzeAuthors(now) == 1
    let fd = getTempDir() / "em_test_feeds.db"
    removeFile(fd)
    var other = openDb(fd)
    other.exec("CREATE TABLE articles (url TEXT, author TEXT)")
    other.exec("INSERT INTO articles VALUES ('http://x/b2', 'Bernd Beispiel')")
    close(other)
    discard s.addArticles(@[NewArticle(title: "Apple and Google meet", url: "http://x/b2", domain: "x",
                                       publishedAt: now - 3600)], now)
    check s.backfillAuthors(fd) == 1
    check s.backfillAuthors(fd) == 0
    check s.backfillAuthors(getTempDir() / "no_such.db") == 0
    removeFile(fd)
    s.close()

suite "merging duplicates":
  test "edges, mentions, alias and star move over; later articles go to the kept entity":
    var s = openStore(":memory:")
    s.addArticle("a1", "Siemens acquires Rheinmetall", "", 2)
    s.addArticle("a2", "Siemens AG meets Bosch", "", 2)          # the legal form is stripped: both are "Siemens"
    s.addArticle("a3", "Rheinmetall and Bosch meet", "", 2)
    s.addArticle("a4", "Rheinmetall and Bosch meet again", "", 2)
    discard s.analyze(now)
    var snap = s.loadSnapshot(now, minMentions = 1)
    let rh = snap.nodes[snap.index("Rheinmetall")].id
    let bo = snap.nodes[snap.index("Bosch")].id
    let rhMentions = snap.nodes[snap.index("Rheinmetall")].mentions
    let boMentions = snap.nodes[snap.index("Bosch")].mentions
    s.setWatch(bo, true)
    check s.mergeEntities(rh, bo)                               # Bosch into Rheinmetall (a test, not a claim)
    check not s.mergeEntities(rh, bo)                           # gone
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.index("Bosch") < 0
    let r = snap.index("Rheinmetall")
    check snap.nodes[r].mentions == rhMentions + boMentions
    check s.aliasesOf(rh)[0] == "Bosch"
    check s.watchedIds() == @[rh]
    for e in snap.edges: check e.a != e.b                       # the pair of the two did not become a loop
    var siemensLinks = 0
    for e in snap.edges:
      if (e.a == int32(r) or e.b == int32(r)) and snap.nodes[if e.a == int32(r): e.b else: e.a].name == "Siemens":
        inc siemensLinks
    check siemensLinks == 1                                     # Siemens-Bosch is now Siemens-Rheinmetall
    s.addArticle("a5", "Bosch opens a plant with Siemens", "", 1)
    discard s.analyze(now)
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.index("Bosch") < 0                               # the old name lands on the kept entity
    check snap.nodes[snap.index("Rheinmetall")].mentions == rhMentions + boMentions + 1
    s.close()

  test "a dismissed pair is remembered":
    var s = openStore(":memory:")
    s.dismissMerge(7, 3)
    s.dismissMerge(3, 7)
    check s.mergeDismissed() == toHashSet([(3'i64 shl 32) or 7])
    s.close()

suite "corrections and tickers":
  test "a ticker's relations count a quarter":
    var s = openStore(":memory:")
    s.addArticle("a1", "Siemens meets Bosch", "", 1)
    s.addArticle("a2", "Liveblog: Siemens meets Bosch", "", 1)
    discard s.analyze(now)
    let st = s.rawDb.prepare("SELECT article_id, SUM(weight) FROM entity_edges GROUP BY article_id ORDER BY article_id")
    var w: seq[float]
    while st.step(): w.add st.colFloat(1)
    finalize(st)
    check w.len == 2 and abs(w[1] - w[0] * 0.25) < 1e-6
    s.close()

  test "hidden entities leave the snapshot and come back":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 1)
    discard s.analyze(now)
    var snap = s.loadSnapshot(now, minMentions = 1)
    let g = snap.nodes[snap.index("Google")].id
    s.setBlocked(g, true)
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.index("Google") < 0
    check snap.blockedIds == @[g] and snap.blockedNames == @["Google"]
    s.setBlocked(g, false)
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.index("Google") >= 0 and snap.blockedIds.len == 0
    s.close()

  test "a corrected type stays for later mentions":
    var s = openStore(":memory:")
    s.addArticle("a1", "Apple and Google meet", "", 1)
    discard s.analyze(now)
    var snap = s.loadSnapshot(now, minMentions = 1)
    s.setType(snap.nodes[snap.index("Google")].id, etTech)
    s.addArticle("a2", "Google and Apple meet again", "", 0.5)
    discard s.analyze(now)
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.nodes[snap.index("Google")].kind == etTech
    s.close()

  test "relations of an older extraction are built again; stars do not report them as news":
    let path = getTempDir() / "em_test_reanalyse.db"
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)
    var s = openStore(path)
    s.addArticle("a1", "Siemens acquires Rheinmetall", "", 1)
    discard s.analyze(now)
    var snap = s.loadSnapshot(now, minMentions = 1)
    let siemens = snap.nodes[snap.index("Siemens")].id
    let rheinmetall = snap.nodes[snap.index("Rheinmetall")].id
    s.setWatch(siemens, true)
    s.setType(rheinmetall, etTech)                           # the user's type: stays
    s.rawDb.exec("UPDATE entities SET entity_type = 'LAW' WHERE canonical_name = 'Siemens'")   # an old extraction's mistake
    s.rawDb.exec("UPDATE em_meta SET value = 1 WHERE key = 'analysis'")   # as if made by the previous extraction
    s.close()
    s = openStore(path)
    check s.hasUnprocessed(now)                              # everything is analysed again
    check s.analyze(now) == 1
    s.rebaseWatchIfDone(now)
    check s.watchEvents().len == 0                           # the rebuilt takeover is no news
    snap = s.loadSnapshot(now, minMentions = 1)
    check snap.nodes[snap.index("Siemens")].id == siemens    # same entity, counted once again
    check snap.nodes[snap.index("Siemens")].mentions == 1
    check snap.nodes[snap.index("Siemens")].kind == etOrg    # decided again by the extraction
    check snap.nodes[snap.index("Rheinmetall")].kind == etTech
    check s.watchedIds() == @[siemens]
    s.close()
    s = openStore(path)
    check not s.hasUnprocessed(now)                          # only once
    s.close()
    for ext in ["", "-wal", "-shm"]: removeFile(path & ext)

suite "article sources":
  test "addArticles ignores known urls; the id is EchoChamber's":
    var s = openStore(":memory:")
    let a = NewArticle(title: "Apple meets Google", url: "http://x/1", domain: "x", publishedAt: now - 100)
    check s.addArticles(@[a, a], now) == 1
    check s.addArticles(@[a], now) == 0
    check articleId("http://x/1").len == 16
    check s.knownUrls() == @["http://x/1"]
    check s.addArticles(@[NewArticle(title: "future", url: "http://x/2", publishedAt: now + 99999)], now) == 1
    check s.analyze(now) == 2
    s.close()

  test "importFrom copies the recent articles of an EchoChamber database once":
    let mx = getTempDir() / "entitymesh_test_matrix.db"
    for suffix in ["", "-wal", "-shm"]: removeFile(mx & suffix)
    var other = openStore(mx)                       # same articles table
    other.addArticle("e1", "Apple and Google meet", "", 1)
    other.addArticle("e2", "Old news", "", 90)
    other.close()
    var s = openStore(":memory:")
    check s.importFrom(mx, now) == 1                # the 90 days old one is outside the window
    check s.importFrom(mx, now) == 0
    check s.importFrom(getTempDir() / "no_such.db", now) == 0
    check s.analyze(now) == 1
    # the same article arriving by feed does not become a second row
    check s.addArticles(@[NewArticle(id: "e1", title: "Apple and Google meet", url: "http://x/e1", publishedAt: now)], now) == 0
    s.close()
    for suffix in ["", "-wal", "-shm"]: removeFile(mx & suffix)

  test "opening deletes articles (and their relations) older than 60 days":
    let path = getTempDir() / "entitymesh_test_prune.db"
    for suffix in ["", "-wal", "-shm"]: removeFile(path & suffix)
    var s = openStore(path)
    s.addArticle("a1", "Apple and Google meet", "", 1)
    s.rawDb.exec("INSERT INTO articles (id,title,url,publisher_domain,published_at,pos_x,pos_y,created_at) " &
                 "VALUES ('old','Old','http://old','x',1000,0,0,1000)")
    s.close()
    s = openStore(path)
    let st = s.rawDb.prepare("SELECT COUNT(*) FROM articles")
    check st.step() and st.colInt(0) == 1
    finalize(st)
    s.close()
    for suffix in ["", "-wal", "-shm"]: removeFile(path & suffix)

suite "ai verdicts":
  proc fixture(): Store =
    result = openStore(":memory:")
    result.addArticle("a1", "Tesla meets Nvidia", "", 1)
    result.addArticle("a2", "Tesla meets Nvidia again", "", 2)
    discard result.analyze(now)

  test "verdicts apply only with useAi: invalid hides, type is corrected, importance rates":
    var s = fixture()
    let plain = s.loadSnapshot(now)
    let tesla = plain.nodes[plain.index("Tesla")].id
    let nvidia = plain.nodes[plain.index("Nvidia")].id
    s.saveRatings(@[EntRating(id: tesla, valid: true, kind: "TECH", importance: 8),
                    EntRating(id: nvidia, valid: false, kind: "", importance: 0)], now)
    check s.loadSnapshot(now).index("Nvidia") >= 0            # AI off: nothing changes
    let ai = s.loadSnapshot(now, useAi = true)
    check ai.index("Nvidia") < 0
    check ai.nodes.len == 0 or ai.nodes[ai.index("Tesla")].kind == etTech
    check s.aiCounts() == (1, 1)
    check s.ratedAt().len == 2
    s.close()

  test "the AI relation replaces plain co-occurrence only":
    var s = fixture()
    let plain = s.loadSnapshot(now)
    check plain.edges[0].kind == rkCo
    let a = plain.nodes[plain.edges[0].a].id
    let b = plain.nodes[plain.edges[0].b].id
    s.saveRelRatings(@[RelRating(lo: min(a, b), hi: max(a, b), kind: rkCoop, dir: 0)], now)
    check s.ratedPairs().len == 1
    check s.loadSnapshot(now, useAi = true).edges[0].kind == rkCoop
    check s.loadSnapshot(now).edges[0].kind == rkCo
    s.close()

  test "an invalid verdict goes on the deny list: a new analysis does not create the entity again":
    var s = fixture()
    let plain = s.loadSnapshot(now)
    let nvidia = plain.nodes[plain.index("Nvidia")].id
    s.saveRatings(@[EntRating(id: nvidia, valid: false, importance: 0, reason: "test")], now)
    check s.rejectedNames() == @[("Nvidia", "test")]
    s.addArticle("a3", "Tesla meets Nvidia once more", "", 0.5)
    discard s.analyze(now)
    check s.loadSnapshot(now).nodes[s.loadSnapshot(now).index("Tesla")].mentions == 3
    var again = s.loadSnapshot(now).index("Nvidia")
    check again < 0 or s.loadSnapshot(now).nodes[again].mentions == 2   # not counted for a3
    s.saveRatings(@[EntRating(id: nvidia, valid: true, importance: 5)], now)   # judged valid later: off the list
    check s.rejectedNames().len == 0
    s.close()

  test "showing an entity again overrides the AI verdict and the deny list":
    var s = fixture()
    let nvidia = s.loadSnapshot(now).nodes[s.loadSnapshot(now).index("Nvidia")].id
    s.saveRatings(@[EntRating(id: nvidia, valid: false, importance: 0, reason: "test")], now)
    s.setBlocked(nvidia, true)
    s.setBlocked(nvidia, false)
    check s.rejectedNames().len == 0
    check s.loadSnapshot(now, useAi = true).index("Nvidia") >= 0
    s.close()

  test "the sweep offers unrated entities with enough mentions, the most mentioned first":
    var s = fixture()
    s.addArticle("a3", "Tesla opens a plant", "", 0.5)
    discard s.analyze(now)
    let c = s.unratedCandidates(2, 10)
    check c.len == 2 and c[0].name == "Tesla" and c[0].mentions == 3
    check s.unratedCandidates(3, 10).len == 1
    s.saveRatings(@[EntRating(id: c[0].id, valid: true, importance: 5)], now)
    check s.unratedCandidates(2, 10).len == 1
    s.close()

  test "token usage accumulates":
    var s = openStore(":memory:")
    check s.aiUsage() == (0, 0, 0)
    s.addAiUsage(1, 1200, 300)
    s.addAiUsage(1, 800, 200)
    check s.aiUsage() == (2, 2000, 500)
    s.close()
