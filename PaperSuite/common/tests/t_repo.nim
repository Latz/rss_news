discard """
  disabled: "linux"   # needs winim / winsqlite3.dll
"""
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

proc hits(db: Db, query: string): int = db.countPapers(PageQuery(text: query))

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
    let first = db.upsertPaper("arxiv:1", paper("First", arxiv = "1", authors = @["A B", "C D"]), now)
    check first.isNew and first.id > 0
    let second = db.upsertPaper("arxiv:1", paper("First (v2)", arxiv = "1", authors = @[], cat = "cs.PL"), now + 10)
    check not second.isNew and second.id == first.id
    let detail = db.loadDetail(first.id)
    check detail.title == "First (v2)"
    check detail.authors == @["A B", "C D"]                    # empty never overwrites
    check detail.category == "cs.SE cs.PL"                     # categories merge
    check detail.abstractRaw == "abstract of First (v2)"
    check detail.gistSummary == @["g1", "g2"]
    check db.countPapers(PageQuery()) == 1
  test "loadDetail of nothing":
    check fresh().loadDetail(99).id == 0
  test "windows are newest first with limit/offset":
    let db = fresh()
    for i in 0 ..< 25:
      discard db.upsertPaper("k" & $i, paper("P" & $i, arxiv = $i, ageDays = i), now)
    check db.countPapers(PageQuery()) == 25
    let firstPage = db.loadPage(PageQuery(), 10, 0)
    check firstPage.len == 10 and firstPage[0].title == "P0" and firstPage[9].title == "P9"
    let thirdPage = db.loadPage(PageQuery(), 10, 20)
    check thirdPage.len == 5 and thirdPage[4].title == "P24"
    check db.loadPage(PageQuery(), 10, 100).len == 0
    check firstPage[0].abstractRaw == ""                         # list rows stay light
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
    for query in ["\"", "a OR", "NEAR(", "title:", "*", "(((", "a\"b"]:
      discard db.countPapers(PageQuery(text: query))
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
    let first = db.upsertPaper("a", paper("A", score = 90), now).id
    let second = db.upsertPaper("b", paper("B", score = 60), now).id
    discard db.upsertPaper("c", paper("C", score = 20), now)
    discard db.upsertPaper("d", paper("D", score = 99, pdf = ""), now)
    check db.pendingDownloads(50, 3, 10).len == 2
    check db.pendingDownloads(50, 3, 10)[0].id == first        # best first
    db.markDownloaded(first, "V\\a.pdf")
    check db.pendingDownloads(50, 3, 10).len == 1
    check db.loadDetail(first).isPdfDownloaded and db.loadDetail(first).localPdfPath == "V\\a.pdf"
    for _ in 1 .. 3: db.markDownloadFailed(second)
    check db.pendingDownloads(50, 3, 10).len == 0          # gave up
  test "prune keeps vault papers":
    let db = fresh()
    let first = db.upsertPaper("a", paper("Old kept", ageDays = 900), now).id
    discard db.upsertPaper("b", paper("Old dropped", ageDays = 900), now)
    discard db.upsertPaper("c", paper("Young", ageDays = 2), now)
    db.markDownloaded(first, "x")
    db.prune(365, now)
    check db.countPapers(PageQuery()) == 2
  test "rescore follows the clock":
    let db = fresh()
    let cfg = defaultScoreConfig()
    let id = db.upsertPaper("a", paper("fuzzing compiler", ageDays = 1), now).id
    check db.rescore(cfg, now) == 1
    let score = db.loadDetail(id).relevanceScore
    discard db.rescore(cfg, now + 200 * 86400)
    check db.loadDetail(id).relevanceScore < score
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
    let first = db.upsertPaper("a", paper("A", score = 90), now).id
    db.markDownloaded(first, "V\a.pdf")
    check db.pendingDownloads(50, 3, 10).len == 0
    db.clearDownloaded(first)
    check not db.loadDetail(first).isPdfDownloaded and db.loadDetail(first).localPdfPath == ""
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
    let topics = db.listTopics
    check topics.len == 1 and topics[0].terms == @["memory safety", "use-after-free"]
    db.removeTopic("MEMORY SAFETY")
    check db.listTopics.len == 0
  test "topic limit":
    let db = fresh()
    for i in 1 .. MaxTopics: check db.addTopic(Topic(name: "t" & $i, terms: @["x"], category: ""))
    check not db.addTopic(Topic(name: "one too many", terms: @["x"], category: ""))
  test "new matches are unseen, backfilled ones are seen":
    let db = fresh()
    let old = db.upsertPaper("old", paper("Memory safety in C"), now).id
    let topic = Topic(name: "Memory", terms: @["memory safety"], category: "")
    check db.addTopic(topic)
    check db.rematchTopic(topic) == 1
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
    let first = db.upsertPaper("a", paper("Alpha"), now).id
    discard db.upsertPaper("b", paper("Beta"), now)
    let third = db.upsertPaper("c", paper("Gamma"), now).id
    db.setWatch(first, @["One"], false)
    db.setWatch(third, @["Two"], false)
    check db.countPapers(PageQuery(topic: "*")) == 2
    check db.countPapers(PageQuery(topic: "one")) == 1           # names compare case-insensitively
    check db.countPapers(PageQuery(topic: "Two", text: "gamma")) == 1
    check db.countPapers(PageQuery(topic: "Two", text: "alpha")) == 0
  test "mark seen: one paper, or everything the view lists":
    let db = fresh()
    let first = db.upsertPaper("a", paper("Alpha"), now).id
    let second = db.upsertPaper("b", paper("Beta"), now).id
    let third = db.upsertPaper("c", paper("Gamma"), now).id
    for id in [first, second, third]: db.setWatch(id, @["T"], false)
    db.markWatchSeen(first)
    check db.watchNewTotal == 2
    db.markAllWatchSeen(PageQuery(text: "beta"))
    check db.watchNewTotal == 1 and db.loadDetail(third).watchNew
    db.markAllWatchSeen(PageQuery(topic: "*"))
    check db.watchNewTotal == 0
  test "removing a topic and pruning clean the watch table":
    let db = fresh()
    let first = db.upsertPaper("a", paper("Old", ageDays = 900), now).id
    let second = db.upsertPaper("b", paper("Young"), now).id
    check db.addTopic(Topic(name: "T", terms: @["x"], category: ""))
    db.setWatch(first, @["T"], false)
    db.setWatch(second, @["T"], false)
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
    let first = db.upsertPaper("a", paper("Rust borrow checker"), now).id
    let second = db.upsertPaper("b", paper("Fuzzing with AFL"), now).id
    let third = db.upsertPaper("c", paper("Rust fuzzing harness"), now).id
    check db.addTopic(Topic(name: "Lang", terms: @["rust"], category: ""))
    db.setWatch(first, @["Lang"], false)
    db.setWatch(third, @["Lang"], false)
    check db.replaceTopic(Topic(name: "LANG", terms: @["fuzz"], category: "")) == 2       # any case of the name
    check db.listTopics[0].name == "Lang" and db.listTopics[0].terms == @["fuzz"]
    check db.loadDetail(first).topics.len == 0                       # no longer matches
    check not db.loadDetail(second).watchNew and db.loadDetail(second).topics == @["Lang"]   # new match: seen
    check db.loadDetail(third).watchNew                              # still matches: still unseen
    check db.replaceTopic(Topic(name: "Unknown", terms: @["x"], category: "")) == -1
    check db.replaceTopic(Topic(name: "Lang", terms: @[], category: "")) == -1
    check db.listTopics[0].terms == @["fuzz"]

suite "filters, sort, counts":
  test "onlyPdf, onlyNew and sort":
    let db = fresh()
    let first = db.upsertPaper("a", paper("Alpha", ageDays = 3, score = 90), now).id
    let second = db.upsertPaper("b", paper("Beta", ageDays = 1, score = 60), now).id
    discard db.upsertPaper("c", paper("Gamma", ageDays = 2, score = 75, cat = "cs.PL"), now)
    db.markDownloaded(first, "x.pdf")
    check db.addTopic(Topic(name: "T", terms: @["x"], category: ""))
    db.setWatch(second, @["T"], false)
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
