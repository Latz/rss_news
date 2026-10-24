import std/unittest
import appinfo
import types, topics, db/paper_repo, engine/scorer

setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                    daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))

const now = 1_800_000_000'i64

func paper(title: string, arxiv = "", doi = "", authors: seq[string] = @[], cat = "cs.SE", ageDays = 1,
           score = 50'f32, pdf = "https://x/y.pdf"): PaperItem =
  PaperItem(title: title, arxivId: arxiv, doi: doi, authors: authors, category: cat, pdfUrl: pdf,
            publishedAt: now - ageDays.int64 * 86400, relevanceScore: score, abstractRaw: "abstract of " & title,
            gistSummary: @["g1", "g2"])

proc fresh(): Db = openRepo(":memory:")

proc hits(db: Db, q: string): int = db.countPapers(PageQuery(text: q))

suite "ftsQuery":
  test "words become prefixes, punctuation a phrase":
    check ftsQuery("fuzz sqlite") == "\"fuzz\"* \"sqlite\"*"
    check ftsQuery("10.1145/3600062") == "\"10.1145/3600062\""
    check ftsQuery("cs.SE") == "\"cs.SE\""
  test "operators and quotes are neutralized":
    check ftsQuery("a\" OR title:b*") == "\"a\"* \"OR\"* \"title:b*\""
    check ftsQuery("   ") == ""
    check ftsQuery("*** ---") == ""
    check ftsQuery("\"\"") == ""

suite "papers":
  test "upsert new, then update by identity":
    let db = fresh()
    let a = db.upsertPaper("arxiv:1", paper("First", arxiv = "1", authors = @["A B", "C D"]), now)
    check a.isNew and a.id > 0
    let b = db.upsertPaper("arxiv:1", paper("First (v2)", arxiv = "1", authors = @[], cat = "cs.PL"), now + 10)
    check not b.isNew and b.id == a.id
    let d = db.loadDetail(a.id)
    check d.title == "First (v2)"
    check d.authors == @["A B", "C D"]                    # empty never overwrites
    check d.category == "cs.SE cs.PL"                     # categories merge
    check d.abstractRaw == "abstract of First (v2)"
    check d.gistSummary == @["g1", "g2"]
    check db.countPapers(PageQuery()) == 1
  test "loadDetail of nothing":
    check fresh().loadDetail(99).id == 0
  test "windows are newest first with limit/offset":
    let db = fresh()
    for i in 0 ..< 25:
      discard db.upsertPaper("k" & $i, paper("P" & $i, arxiv = $i, ageDays = i), now)
    check db.countPapers(PageQuery()) == 25
    let w1 = db.loadPage(PageQuery(), 10, 0)
    check w1.len == 10 and w1[0].title == "P0" and w1[9].title == "P9"
    let w3 = db.loadPage(PageQuery(), 10, 20)
    check w3.len == 5 and w3[4].title == "P24"
    check db.loadPage(PageQuery(), 10, 100).len == 0
    check w1[0].abstractRaw == ""                         # list rows stay light
  test "min score and category filters":
    let db = fresh()
    discard db.upsertPaper("a", paper("Low", score = 10, cat = "cs.SE"), now)
    discard db.upsertPaper("b", paper("High", score = 80, cat = "cs.PL cs.SE"), now)
    discard db.upsertPaper("c", paper("Other", score = 90, cat = "cs.SEX"), now)
    check db.countPapers(PageQuery(minScore: 0)) == 3
    check db.countPapers(PageQuery(category: "cs.SE")) == 2   # token match: cs.SEX is not cs.SE
    check db.loadPage(PageQuery(category: "cs.SE"), 10, 0).len == 2

suite "search":
  test "title prefix, author, doi, arxiv id":
    let db = fresh()
    discard db.upsertPaper("a", paper("Fuzzing SQLite", arxiv = "2410.01234", authors = @["Jane Smith"]), now)
    discard db.upsertPaper("b", paper("Type systems", doi = "10.1145/3600062", authors = @["Bob Lee"]), now)
    check db.hits("fuzz") == 1
    check db.hits("sqlite fuzzing") == 1
    check db.hits("smith") == 1
    check db.hits("jane smi") == 1
    check db.hits("10.1145/3600062") == 1
    check db.hits("2410.01234") == 1
    check db.hits("nothing") == 0
    check db.hits("") == 2
  test "hostile input does not break the query":
    let db = fresh()
    discard db.upsertPaper("a", paper("Alpha"), now)
    for q in ["\"", "a OR", "NEAR(", "title:", "*", "(((", "a\"b"]:
      discard db.countPapers(PageQuery(text: q))
  test "index follows updates and deletes":
    let db = fresh()
    discard db.upsertPaper("a", paper("Alpha"), now)
    discard db.upsertPaper("a", paper("Omega"), now)
    check db.hits("alpha") == 0
    check db.hits("omega") == 1
    db.prune(1, now + 10 * 86400)
    check db.hits("omega") == 0

suite "vault bookkeeping":
  test "pending downloads, success, failures":
    let db = fresh()
    let a = db.upsertPaper("a", paper("A", score = 90), now).id
    let b = db.upsertPaper("b", paper("B", score = 60), now).id
    discard db.upsertPaper("c", paper("C", score = 20), now)
    discard db.upsertPaper("d", paper("D", score = 99, pdf = ""), now)
    check db.pendingDownloads(50, 3, 10).len == 2
    check db.pendingDownloads(50, 3, 10)[0].id == a        # best first
    db.markDownloaded(a, "V\\a.pdf")
    check db.pendingDownloads(50, 3, 10).len == 1
    check db.loadDetail(a).isPdfDownloaded and db.loadDetail(a).localPdfPath == "V\\a.pdf"
    for _ in 1 .. 3: db.markDownloadFailed(b)
    check db.pendingDownloads(50, 3, 10).len == 0          # gave up
  test "prune keeps vault papers":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Old kept", ageDays = 900), now).id
    discard db.upsertPaper("b", paper("Old dropped", ageDays = 900), now)
    discard db.upsertPaper("c", paper("Young", ageDays = 2), now)
    db.markDownloaded(a, "x")
    db.prune(365, now)
    check db.countPapers(PageQuery()) == 2
  test "rescore follows the clock":
    let db = fresh()
    let cfg = defaultScoreConfig()
    let id = db.upsertPaper("a", paper("fuzzing compiler", ageDays = 1), now).id
    check db.rescore(cfg, now) == 1
    let s1 = db.loadDetail(id).relevanceScore
    discard db.rescore(cfg, now + 200 * 86400)
    check db.loadDetail(id).relevanceScore < s1
  test "categories by popularity":
    let db = fresh()
    discard db.upsertPaper("a", paper("A", cat = "cs.PL cs.SE"), now)
    discard db.upsertPaper("b", paper("B", cat = "cs.SE"), now)
    discard db.upsertPaper("c", paper("C", cat = "cs.SE"), now)
    discard db.upsertPaper("d", paper("D", cat = ""), now)
    check db.categories == @["cs.SE", "cs.PL"]

suite "meta":
  test "get and set":
    let db = fresh()
    check db.getMeta("daemon_rowid") == ""
    db.setMeta("daemon_rowid", "42")
    db.setMeta("daemon_rowid", "43")
    check db.getMeta("daemon_rowid") == "43"
  test "rescore covers more than one chunk":
    let db = fresh()
    db.execScript("BEGIN;")
    for i in 0 ..< 2500:
      discard db.upsertPaper("k" & $i, paper("compiler fuzzing " & $i, ageDays = i mod 30, score = 0), now)
    db.execScript("COMMIT;")
    check db.rescore(defaultScoreConfig(), now) == 2500
    check db.loadPage(PageQuery(), 1, 2499)[0].relevanceScore > 0     # the last chunk was rescored too

suite "vanished files":
  test "clearDownloaded makes the paper pending again":
    let db = fresh()
    let a = db.upsertPaper("a", paper("A", score = 90), now).id
    db.markDownloaded(a, "V\a.pdf")
    check db.pendingDownloads(50, 3, 10).len == 0
    db.clearDownloaded(a)
    check not db.loadDetail(a).isPdfDownloaded and db.loadDetail(a).localPdfPath == ""
    check db.pendingDownloads(50, 3, 10).len == 1

suite "watched topics":
  test "create, add a term, list, remove":
    let db = fresh()
    check db.addTopic(Topic(name: "Memory safety", terms: @["memory safety"], category: ""))
    check not db.addTopic(Topic(name: "memory SAFETY", terms: @["x"], category: ""))      # same name, any case
    check not db.addTopic(Topic(name: "Empty", terms: @[], category: ""))
    check db.addTermToTopic("memory safety", "use-after-free")                           # name matched case-insensitively
    check not db.addTermToTopic("Memory safety", "USE-after-free")
    check not db.addTermToTopic("Unknown", "x")
    let ts = db.listTopics
    check ts.len == 1 and ts[0].terms == @["memory safety", "use-after-free"]
    db.removeTopic("MEMORY SAFETY")
    check db.listTopics.len == 0
  test "topic limit":
    let db = fresh()
    for i in 1 .. MaxTopics: check db.addTopic(Topic(name: "t" & $i, terms: @["x"], category: ""))
    check not db.addTopic(Topic(name: "one too many", terms: @["x"], category: ""))
  test "new matches are unseen, backfilled ones are seen":
    let db = fresh()
    let old = db.upsertPaper("old", paper("Memory safety in C"), now).id
    let t = Topic(name: "Memory", terms: @["memory safety"], category: "")
    check db.addTopic(t)
    check db.rematchTopic(t) == 1
    check db.watchNewTotal == 0                                  # a new topic does not light up old papers
    check db.loadDetail(old).topics == @["Memory"] and not db.loadDetail(old).watchNew
    let fresh1 = db.upsertPaper("new", paper("More memory safety", ageDays = 0), now).id
    db.setWatch(fresh1, @["Memory"], false)
    check db.watchNewTotal == 1
    check db.loadPage(PageQuery(), 10, 0)[0].watchNew            # newest first: the new one
    check db.watchSummary == @[(topic: "Memory", fresh: 1, total: 2)]
    db.setWatch(fresh1, @["Memory"], true)                       # recording again never changes a state
    check db.watchNewTotal == 1
  test "filter by any topic or by name":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Alpha"), now).id
    discard db.upsertPaper("b", paper("Beta"), now)
    let c = db.upsertPaper("c", paper("Gamma"), now).id
    db.setWatch(a, @["One"], false)
    db.setWatch(c, @["Two"], false)
    check db.countPapers(PageQuery(topic: "*")) == 2
    check db.countPapers(PageQuery(topic: "one")) == 1           # names compare case-insensitively
    check db.countPapers(PageQuery(topic: "Two", text: "gamma")) == 1
    check db.countPapers(PageQuery(topic: "Two", text: "alpha")) == 0
  test "mark seen: one paper, or everything the view lists":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Alpha"), now).id
    let b = db.upsertPaper("b", paper("Beta"), now).id
    let c = db.upsertPaper("c", paper("Gamma"), now).id
    for id in [a, b, c]: db.setWatch(id, @["T"], false)
    db.markWatchSeen(a)
    check db.watchNewTotal == 2
    db.markAllWatchSeen(PageQuery(text: "beta"))
    check db.watchNewTotal == 1 and db.loadDetail(c).watchNew
    db.markAllWatchSeen(PageQuery(topic: "*"))
    check db.watchNewTotal == 0
  test "removing a topic and pruning clean the watch table":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Old", ageDays = 900), now).id
    let b = db.upsertPaper("b", paper("Young"), now).id
    check db.addTopic(Topic(name: "T", terms: @["x"], category: ""))
    db.setWatch(a, @["T"], false)
    db.setWatch(b, @["T"], false)
    db.prune(365, now)
    check db.watchSummary == @[(topic: "T", fresh: 1, total: 1)]
    db.removeTopic("T")
    check db.watchSummary.len == 0 and db.watchNewTotal == 0
  test "rematch is chunked and respects the category":
    let db = fresh()
    db.execScript("BEGIN;")
    for i in 0 ..< 2300:
      discard db.upsertPaper("k" & $i, paper("rust compiler " & $i, cat = (if i mod 2 == 0: "cs.PL" else: "cs.SE")), now)
    db.execScript("COMMIT;")
    check db.rematchTopic(Topic(name: "R", terms: @["rust"], category: "cs.PL")) == 1150
    check db.countPapers(PageQuery(topic: "R")) == 1150
  test "replacing the terms: matches follow, unseen ones that still match stay unseen":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Rust borrow checker"), now).id
    let b = db.upsertPaper("b", paper("Fuzzing with AFL"), now).id
    let c = db.upsertPaper("c", paper("Rust fuzzing harness"), now).id
    check db.addTopic(Topic(name: "Lang", terms: @["rust"], category: ""))
    db.setWatch(a, @["Lang"], false)
    db.setWatch(c, @["Lang"], false)
    check db.replaceTopic(Topic(name: "LANG", terms: @["fuzz"], category: "")) == 2       # any case of the name
    check db.listTopics[0].name == "Lang" and db.listTopics[0].terms == @["fuzz"]
    check db.loadDetail(a).topics.len == 0                       # no longer matches
    check not db.loadDetail(b).watchNew and db.loadDetail(b).topics == @["Lang"]   # new match: seen
    check db.loadDetail(c).watchNew                              # still matches: still unseen
    check db.replaceTopic(Topic(name: "Unknown", terms: @["x"], category: "")) == -1
    check db.replaceTopic(Topic(name: "Lang", terms: @[], category: "")) == -1
    check db.listTopics[0].terms == @["fuzz"]

suite "filters, sort, counts":
  test "onlyPdf, onlyNew and sort":
    let db = fresh()
    let a = db.upsertPaper("a", paper("Alpha", ageDays = 3, score = 90), now).id
    let b = db.upsertPaper("b", paper("Beta", ageDays = 1, score = 60), now).id
    discard db.upsertPaper("c", paper("Gamma", ageDays = 2, score = 75, cat = "cs.PL"), now)
    db.markDownloaded(a, "x.pdf")
    check db.addTopic(Topic(name: "T", terms: @["x"], category: ""))
    db.setWatch(b, @["T"], false)
    check db.countPapers(PageQuery(onlyPdf: true)) == 1
    check db.countPapers(PageQuery(onlyNew: true)) == 1
    check db.loadPage(PageQuery(onlyNew: true), 10, 0)[0].title == "Beta"
    check db.loadPage(PageQuery(), 10, 0)[0].title == "Beta"                        # newest first
    check db.loadPage(PageQuery(sort: soBest), 10, 0)[0].title == "Alpha"           # best first
    check db.loadPage(PageQuery(sort: soBest), 1, 1)[0].title == "Gamma"
  test "withGist fills the gist, the default does not":
    let db = fresh()
    discard db.upsertPaper("a", paper("Alpha"), now)
    check db.loadPage(PageQuery(), 10, 0)[0].gistSummary.len == 0
    check db.loadPage(PageQuery(), 10, 0, withGist = true)[0].gistSummary.len > 0
  test "categoryCounts":
    let db = fresh()
    for i in 0 ..< 3: discard db.upsertPaper("s" & $i, paper("S" & $i, cat = "cs.SE cs.PL"), now)
    discard db.upsertPaper("p", paper("P", cat = "cs.PL"), now)
    check db.categoryCounts == @[(category: "cs.SE", count: 3), (category: "cs.PL", count: 1)]
