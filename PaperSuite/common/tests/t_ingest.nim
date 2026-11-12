discard """
  disabled: "linux"   # needs winim / winsqlite3.dll
"""
import std/[json, os, strutils, unittest]
import feedsdb, feedbackend
import appinfo
import feedcore/feedrules
import thememode
when defined(windows): import gfx/theme   # isDark (asks Windows for auto)
import types, topics, ingest, config, db/paper_repo, engine/scorer

setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                    daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))

const now = 1_800_000_000'i64

suite "identity":
  test "arxiv ids":
    check arxivIdOf("https://arxiv.org/abs/2410.01234v2") == "2410.01234"
    check arxivIdOf("oai:arXiv.org:2410.01234v1") == "2410.01234"
    check arxivIdOf("arXiv:2410.12345 Announce Type: new") == "2410.12345"
    check arxivIdOf("https://arxiv.org/pdf/hep-th/9901001v1") == "hep-th/9901001"
    check arxivIdOf("https://example.org/abs/2410.01234") == ""
    check arxivIdOf("https://arxiv.org/abs/12.345") == ""
    check arxivIdOf("arXiv:2410.123456") == ""
    check arxivIdOf("") == ""
  test "dois":
    check doiOf("https://doi.org/10.1145/3600062.") == "10.1145/3600062"
    check doiOf("see (10.1000/XYZ-123), ok") == "10.1000/xyz-123"
    check doiOf("version 10.5 / 10.12/short") == ""
    check doiOf("x110.1145/3600062") == ""
    check doiOf("nothing") == ""
  test "categories from the feed":
    check categoryFromFeed("https://rss.arxiv.org/rss/cs.SE+cs.PL", "") == "cs.SE cs.PL"
    check categoryFromFeed("https://rss.arxiv.org/rss/cs.SE", "") == "cs.SE"
    check categoryFromFeed("http://export.arxiv.org/api/query?search_query=cat:cs.CR&max_results=5", "") == "cs.CR"
    check categoryFromFeed("https://example.org/feed", "cs.DB updates on arXiv.org") == "cs.DB"
    check categoryFromFeed("https://example.org/feed", "Some Journal") == ""
  test "authors":
    check authorsOf("Jane Smith, Bob Lee and C. D. Roe", "") == @["Jane Smith", "Bob Lee", "C. D. Roe"]
    check authorsOf("", "Title\nAuthors: A B; C D\nAbstract: x") == @["A B", "C D"]
    check authorsOf("", "no authors here").len == 0
  test "pdf links":
    check pdfUrlOf("2410.01234", "", "https://arxiv.org/abs/2410.01234", "") == "https://arxiv.org/pdf/2410.01234"
    check pdfUrlOf("", "", "https://x.org/paper.pdf", "") == "https://x.org/paper.pdf"
    check pdfUrlOf("", "", "https://www.biorxiv.org/content/10.1101/2024.01.01.123456v1", "") ==
      "https://www.biorxiv.org/content/10.1101/2024.01.01.123456v1.full.pdf"
    check pdfUrlOf("", "", "https://x.org/a", "get <a href=\"https://x.org/f/a.pdf\">it</a>") == "https://x.org/f/a.pdf"
    check pdfUrlOf("", "10.3389/frai.2026.1973907", "https://x.org/a", "") == "https://www.frontiersin.org/articles/10.3389/frai.2026.1973907/pdf"
    check pdfUrlOf("", "10.1371/journal.pone.0361099", "https://x.org/a", "") ==
      "https://journals.plos.org/plosone/article/file?id=10.1371/journal.pone.0361099&type=printable"
    check pdfUrlOf("", "10.1371/journal.pclm.0000123", "https://x.org/a", "") ==
      "https://journals.plos.org/climate/article/file?id=10.1371/journal.pclm.0000123&type=printable"
    check pdfUrlOf("", "10.1371/journal.pxyz.1", "https://x.org/a", "") == ""
    check pdfUrlOf("", "10.7554/elife.112083", "https://x.org/a", "") == "https://cdn.elifesciences.org/articles/112083/elife-112083-v1.pdf"
    check pdfUrlOf("", "10.5194/acp-26-14655-2026", "https://x.org/a", "") ==
      "https://acp.copernicus.org/articles/26/14655/2026/acp-26-14655-2026.pdf"
    check pdfUrlOf("", "10.5194/other", "https://x.org/a", "") == ""
    check pdfUrlOf("", "", "https://x.org/a", "no pdf") == ""
  test "identity key prefers arxiv, then doi":
    check identityKey("2410.01234", "10.1/x", "g", "l", "t") == "arxiv:2410.01234"
    check identityKey("", "10.1/x", "g", "l", "t") == "doi:10.1/x"
    check identityKey("", "", "g", "l", "t") == "guid:g"
    check identityKey("", "", "", "", "T") == "title:t"

const arxivRow = DbArticle(
  rowid: 1, feedUrl: "https://rss.arxiv.org/rss/cs.SE+cs.PL", feedTitle: "cs.SE updates on arXiv.org",
  title: "Fuzzing the Rust compiler", url: "https://arxiv.org/abs/2410.01234", guid: "oai:arXiv.org:2410.01234v1",
  summary: "arXiv:2410.01234v1 Announce Type: new Abstract: Compiler bugs remain a problem for systems software. " &
           "We propose a fuzzing approach for the Rust compiler. It finds 12 bugs and is 3x faster than prior work.",
  publishedAt: now - 3600)

suite "entries become papers":
  test "daemon row":
    let (key, paper) = toPaper(toEntry(arxivRow), defaultScoreConfig(), now)
    check key == "arxiv:2410.01234"
    check paper.arxivId == "2410.01234" and paper.category == "cs.SE cs.PL"
    check paper.pdfUrl == "https://arxiv.org/pdf/2410.01234"
    check paper.abstractRaw.startsWith("Compiler bugs")
    check paper.gistSummary.len == 3
    check paper.relevanceScore > 40
  test "own fetch brings authors and categories":
    var entry = toEntry(arxivRow)
    entry.author = "Jane Smith, Bob Lee"
    entry.categories = @["cs.SE", "cs.LO"]
    let (_, paper) = toPaper(entry, defaultScoreConfig(), now)
    check paper.authors == @["Jane Smith", "Bob Lee"]
    check paper.category == "cs.SE cs.LO"                          # its own categories, not the feed's
  test "unknown date falls back to now":
    var entry = toEntry(arxivRow)
    entry.published = 0
    check toPaper(entry, defaultScoreConfig(), now).paper.publishedAt == now

suite "storing":
  test "duplicates merge, junk is skipped":
    let db = openRepo(":memory:")
    let cfg = defaultScoreConfig()
    var other = arxivRow
    other.feedUrl = "https://rss.arxiv.org/rss/cs.CR"            # the same paper listed in a second category feed
    other.feedTitle = ""
    var junk = arxivRow
    junk.title = ""
    check db.ingestDaemonRows(cfg, @[arxivRow, other, junk]) == 1
    check db.ingestDaemonRows(cfg, @[arxivRow]) == 0
    let rows = db.loadPage(PageQuery(), 10, 0)
    check rows.len == 1
    check rows[0].category == "cs.SE cs.PL cs.CR"
    check db.countPapers(PageQuery(text: "fuzzing")) == 1

suite "feeds":
  test "feeds file":
    check parseFeedsFile("# c\n\nhttps://a.org/x  My Feed\nhttps://b.org/y\n").len == 2
    check parseFeedsFile("https://a.org/x  My Feed")[0] == (url: "https://a.org/x", name: "My Feed")
  test "sync creates the file with examples and adds each feed once":
    let dir = getTempDir() / "paperradar_t_ingest"
    removeDir(dir)
    let db = openRepo(":memory:")
    db.initFeeds()
    let path = feedsFilePath(dir)
    check db.syncFeedsFile(path).len == 2
    check fileExists(path)
    check db.syncFeedsFile(path).len == 0
    check db.listFeeds.len == 2 and db.feedEntries[0].enabled
    removeDir(dir)
  test "adopting the daemon's list":
    let db = openRepo(":memory:")
    db.initFeeds()
    discard db.addFeed("https://a.org/x", "A")
    discard db.addFeed("https://b.org/y", "B")
    # the daemon holds A and a new C; B is gone from its list
    let changed = db.adoptDaemonFeeds(@[FeedEntry(url: "https://a.org/x", name: "A", enabled: true),
                                        FeedEntry(url: "https://c.org/z", name: "C", enabled: true)])
    check changed
    let feeds = db.listFeeds
    check feeds.len == 3
    for feed in feeds:
      case feed.url
      of "https://a.org/x": check feed.enabled
      of "https://b.org/y": check not feed.enabled
      else: check feed.enabled and feed.name == "C"
  test "feeds new in feeds.txt stay on although the daemon does not hold them yet":
    let db = openRepo(":memory:")
    db.initFeeds()
    discard db.addFeed("https://a.org/x", "A")                  # the daemon knows A
    discard db.addFeed("https://n.org/new", "New")              # just added to feeds.txt
    discard db.addFeed("https://b.org/y", "B")                  # dropped by the daemon
    discard db.adoptDaemonFeeds(@[FeedEntry(url: "https://a.org/x", name: "A", enabled: true)],
                                keepOn = @["https://n.org/new"])
    for feed in db.listFeeds:
      check feed.enabled == (feed.url != "https://b.org/y")
    check db.feedEntries.len == 3                               # what the daemon is handed next

suite "config":
  test "defaults when missing or broken":
    check loadConfigFrom("Z:\\nonexistent\\c.json") == defaultConfig()
    let path = getTempDir() / "pr_bad.json"
    writeFile(path, "{ not json")
    check loadConfigFrom(path) == defaultConfig()
    removeFile(path)
  test "values are clamped, weights merge over the defaults":
    let path = getTempDir() / "pr_cfg.json"
    writeFile(path, $ %*{"intervalMin": 0, "vaultThreshold": 250, "keepDays": 1,
                      "keywords": {"Fuzzing": 9, "quantum": 0, "zero knowledge": 4}, "categories": {"cs.CR": 7}})
    let config = loadConfigFrom(path)
    removeFile(path)
    check config.intervalMin == 1 and config.vaultThreshold == 100 and config.keepDays == 7
    let scores = scoreConfig(config)
    check ("fuzzing", 9'f32) in scores.keywords and ("fuzzing", 4'f32) notin scores.keywords
    check ("zero knowledge", 4'f32) in scores.keywords
    check ("compiler", 4'f32) in scores.keywords                   # untouched default stays
    for (t, _) in scores.keywords: check t != "quantum"            # weight 0 drops the default
    check ("cs.CR", 7'f32) in scores.categories and ("cs.CR", 3'f32) notin scores.categories
    check scores.vaultThreshold == 100

suite "hal":
  test "document ids without the version":
    check halIdOf("https://hal.science/hal-05727825v4") == "hal-05727825"
    check halIdOf("https://inria.hal.science/hal-05659242v1") == "hal-05659242"
    check halIdOf("https://shs.hal.science/halshs-04968381v1") == "halshs-04968381"
    check halIdOf("https://hal.science/hal-05727825") == "hal-05727825"
    check halIdOf("https://hal.archives-ouvertes.fr/tel-01234567v2?x=1") == "tel-01234567"
    check halIdOf("https://hal.science/hal-05727825v4/document") == ""
    check halIdOf("https://example.org/hal-05727825v4") == ""
    check halIdOf("https://hal.science/search/index") == ""
    check halIdOf("https://hal.science/hal-05727825vx") == ""
  test "title prefix":
    check stripHalPrefix("[hal-05727825] Eine direkte Beziehung", "https://hal.science/hal-05727825v4") == "Eine direkte Beziehung"
    check stripHalPrefix("[hal-05727825] x", "https://example.org/a") == "[hal-05727825] x"
    check stripHalPrefix("[Draft] Titel", "https://hal.science/hal-1v1") == "[Draft] Titel"
  test "pdf link and category":
    check pdfUrlOf("", "", "https://hal.science/hal-05727825v4", "") == "https://hal.science/hal-05727825v4/document"
    check pdfUrlOf("", "", "https://inria.hal.science/hal-05659242v1?lang=en", "") == "https://inria.hal.science/hal-05659242v1/document"
    check categoryFromFeed("https://api.archives-ouvertes.fr/search/?q=*:*&fq=language_s:de&wt=rss", "") == "hal.de"
    check categoryFromFeed("https://api.archives-ouvertes.fr/search/?q=*:*&wt=rss", "") == "hal"
  test "new versions are the same paper, a german entry becomes a paper":
    check identityKey("", "", "g1", "https://hal.science/hal-05727825v1", "t") == "hal:hal-05727825"
    check identityKey("", "", "g4", "https://hal.science/hal-05727825v4", "t") == "hal:hal-05727825"
    let feed = "https://api.archives-ouvertes.fr/search/?q=*:*&fq=language_s:de&wt=rss"
    var entry = RawEntry(guid: "g", title: "[hal-05727825] Statische Analyse zur Speichersicherheit", link: "https://hal.science/hal-05727825v4",
                     feedUrl: feed, author: "Michael Stanimirov",
                     body: "Wir stellen ein Verfahren vor. Es ist schnell. Die Evaluation zeigt gute Ergebnisse.", published: now - 3600)
    let (key, paper) = toPaper(entry, defaultScoreConfig(), now)
    check key == "hal:hal-05727825"
    check paper.title == "Statische Analyse zur Speichersicherheit" and paper.category == "hal.de"
    check paper.pdfUrl == "https://hal.science/hal-05727825v4/document" and paper.authors == @["Michael Stanimirov"]
    let db = openRepo(":memory:")
    check db.storeEntries(defaultScoreConfig(), @[entry]) == 1
    entry.link = "https://hal.science/hal-05727825v5"
    entry.title = "[hal-05727825] Statische Analyse zur Speichersicherheit (überarbeitet)"
    check db.storeEntries(defaultScoreConfig(), @[entry]) == 0           # version 5 updates, it does not duplicate
    check db.loadPage(PageQuery(), 10, 0).len == 1

suite "topics at ingestion":
  test "a new matching paper is an unseen hit, an unrelated one is not":
    let db = openRepo(":memory:")
    let topicsList = @[Topic(name: "Rust", terms: @["rust"], category: "")]
    let rows = @[arxivRow]
    var other = arxivRow
    other.url = "https://arxiv.org/abs/2410.99999"
    other.guid = "oai:arXiv.org:2410.99999v1"
    other.title = "Quantum annealing"
    other.summary = "arXiv:2410.99999v1 Announce Type: new Abstract: Nothing to do with the topic."
    check db.ingestDaemonRows(defaultScoreConfig(), rows & @[other], topicsList) == 2
    check db.watchNewTotal == 1
    check db.countPapers(PageQuery(topic: "Rust")) == 1
    check db.loadPage(PageQuery(topic: "Rust"), 5, 0)[0].title == "Fuzzing the Rust compiler"
  test "a known paper seen again does not turn a seen match into an unseen one":
    let db = openRepo(":memory:")
    let topicsList = @[Topic(name: "Rust", terms: @["rust"], category: "")]
    discard db.ingestDaemonRows(defaultScoreConfig(), @[arxivRow], topicsList)
    db.markAllWatchSeen(PageQuery(topic: "*"))
    check db.ingestDaemonRows(defaultScoreConfig(), @[arxivRow], topicsList) == 0
    check db.watchNewTotal == 0

suite "feed list from the editor":
  test "applyFeedList adds, renames, switches and removes; papers stay":
    let db = openRepo(":memory:")
    db.initFeeds()
    discard db.addFeed("https://a.org/rss", "A")
    discard db.addFeed("https://b.org/rss", "B")
    discard db.upsertPaper("k", PaperItem(title: "kept", arxivId: "1"), now)
    check not db.applyFeedList(@[FeedRow(url: "https://a.org/rss", name: "A", enabled: true),
                                 FeedRow(url: "https://b.org/rss", name: "B", enabled: true)])
    check db.applyFeedList(@[FeedRow(url: "https://a.org/rss", name: "Alpha", enabled: false),
                             FeedRow(url: "https://c.org/rss", name: "C", enabled: true)])
    let feeds = db.listFeeds
    check feeds.len == 2
    check feeds[0].url == "https://a.org/rss" and feeds[0].name == "Alpha" and not feeds[0].enabled
    check feeds[1].url == "https://c.org/rss" and feeds[1].enabled
    check db.countPapers(PageQuery()) == 1
  test "rewriteFeedsFile keeps the comment header, so a removed feed does not come back":
    let dir = getTempDir() / "paper_feedsfile_test"
    removeDir(dir)
    createDir(dir)
    let path = feedsFilePath(dir)
    writeFile(path, "# header\n# more\nhttps://a.org/rss A\nhttps://b.org/rss\n")
    rewriteFeedsFile(path, @[FeedRow(url: "https://b.org/rss", name: "", enabled: true)])
    check readFile(path) == "# header\n# more\nhttps://b.org/rss\n"
    let db = openRepo(":memory:")
    db.initFeeds()
    check db.syncFeedsFile(path) == @["https://b.org/rss"]
    check db.listFeeds.len == 1
    removeDir(dir)

suite "settings file":
  test "saveSetting changes one key and keeps the rest":
    let dir = getTempDir() / "paper_cfg_test"
    removeDir(dir)
    let path = dir / "config.json"
    saveSetting(path, "theme", %"light")
    check loadConfigFrom(path).theme == "light"
    writeFile(path, """{"intervalMin": 12, "theme": "auto"}""")
    saveSetting(path, "theme", %"dark")
    let config = loadConfigFrom(path)
    check config.theme == "dark" and config.intervalMin == 12
    writeFile(path, "not json")
    saveSetting(path, "theme", %"light")
    check readFile(path) == "not json"
    removeDir(dir)
  test "theme modes cycle and parse":
    check nextMode(tmAuto) == tmLight and nextMode(tmLight) == tmDark and nextMode(tmDark) == tmAuto
    check parseThemeMode("dark") == tmDark and parseThemeMode("junk") == tmAuto and $tmLight == "light"
    when defined(windows): check isDark(tmDark) and not isDark(tmLight)
