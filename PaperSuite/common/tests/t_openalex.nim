discard """
  disabled: "linux"   # needs winim / winsqlite3.dll
"""
import std/[json, strutils, unittest]
import appinfo
import ingest, openalex, db/paper_repo, engine/scorer

setAppInfo(AppInfo(name: "PaperRadar", dataDirName: "PaperRadar", dbFileName: "paperradar.db",
                    daemonAppId: "paperradar", userAgent: "PaperRadar/0.1"))

const answer = """{"meta": {"count": 3}, "results": [
  {"id": "https://openalex.org/W1", "doi": "https://doi.org/10.1145/3600062", "title": "Grammar-aware fuzzing of SQL engines",
   "publication_date": "2026-10-14",
   "authorships": [{"author": {"display_name": "Jane Smith"}}, {"author": {"display_name": "Lee, Bo"}}],
   "abstract_inverted_index": {"We": [0], "present": [1], "a": [2, 5], "fuzzer": [3], "for": [4], "database": [6], "engines.": [7]},
   "primary_location": {"landing_page_url": "https://dl.acm.org/doi/10.1145/3600062", "pdf_url": "https://dl.acm.org/doi/pdf/10.1145/3600062"},
   "open_access": {"oa_url": null},
   "primary_topic": {"field": {"display_name": "Computer Science"}}},
  {"id": "https://openalex.org/W2", "doi": "https://doi.org/10.48550/arxiv.2410.01234", "title": "An arXiv paper",
   "publication_date": "2026-10-12", "authorships": [], "abstract_inverted_index": null,
   "primary_location": {"landing_page_url": "https://arxiv.org/abs/2410.01234", "pdf_url": null},
   "open_access": {"oa_url": "https://example.org/files/p.pdf"}, "primary_topic": null},
  {"id": "https://openalex.org/W3", "doi": null, "title": null, "display_name": "No DOI, display name only",
   "publication_date": "2099-01-01", "primary_location": null}
]}"""

suite "openalex":
  test "which addresses are OpenAlex":
    check isOpenAlexUrl("https://api.openalex.org/works?search=fuzzing")
    check isOpenAlexUrl("https://API.openalex.org/works?filter=concepts.id:C41008148")
    check not isOpenAlexUrl("https://openalex.org/works")
    check not isOpenAlexUrl("https://rss.arxiv.org/rss/cs.SE")
    check not isOpenAlexUrl("https://api.openalex.org/authors?search=x")
  test "the request gets defaults, the user's own parameters stay":
    let url = requestUrl("https://api.openalex.org/works?search=fuzzing", "KEY")
    check url.startsWith("https://api.openalex.org/works?search=fuzzing&sort=publication_date:desc&per-page=50&select=")
    check url.endsWith("&api_key=KEY")
    let own = requestUrl("https://api.openalex.org/works?search=x&sort=cited_by_count:desc&per_page=10&select=id")
    check own == "https://api.openalex.org/works?search=x&sort=cited_by_count:desc&per_page=10&select=id"
    check requestUrl("https://api.openalex.org/works", "", 1).startsWith("https://api.openalex.org/works?sort=")
    check searchTerm("https://api.openalex.org/works?search=open%20data&sort=x") == "open data"
    check feedTitle("https://api.openalex.org/works?search=open%20data") == "OpenAlex: open data"
  test "the rest between requests grows with the number of feeds when there is no key":
    check everySec(8, false) == 6 * 3600                          # 8 feeds: 8 * 86400 / 40 = 4.8 h, the 6 h floor
    check everySec(20, false) == 43200                            # 20 feeds: 12 h
    check everySec(40, true) == 6 * 3600                          # with a key: always 6 h
    check everySec(0, false) == 6 * 3600
  test "the abstract is rebuilt from the inverted index":
    let j = parseJson("""{"We": [0], "present": [1], "a": [2, 4], "tool": [3]}""")
    check abstractOf(j) == "We present a tool a"
    check abstractOf(nil) == ""
  test "an answer becomes entries":
    let works = parseWorks(answer)
    check works.len == 3
    check works[0].title == "Grammar-aware fuzzing of SQL engines"
    check works[0].guid == "https://doi.org/10.1145/3600062"
    check works[0].link == "https://dl.acm.org/doi/10.1145/3600062"
    check works[0].pdfUrl == "https://dl.acm.org/doi/pdf/10.1145/3600062"
    check works[0].author == "Jane Smith; Lee  Bo"
    check works[0].body == "We present a fuzzer for a database engines."
    check works[0].categories == @["Computer-Science"]
    check works[0].published > 1_700_000_000
    check works[1].link == "https://arxiv.org/abs/2410.01234" and works[1].pdfUrl == "https://example.org/files/p.pdf"
    check works[2].pdfUrl == ""
    check works[2].title == "No DOI, display name only" and works[2].guid == "https://openalex.org/W3"
  test "garbage is refused":
    expect(CatchableError): discard parseWorks("<html>nope</html>")
    expect(CatchableError): discard parseWorks("""{"error": "x"}""")

suite "openalex in the feed list":
  test "an entry is stored like any paper, and an arXiv paper merges with the arXiv feed":
    let db = openRepo(":memory:")
    let cfg = defaultScoreConfig()
    var raws: seq[RawEntry]
    for work in parseWorks(answer):
      raws.add RawEntry(guid: work.guid, title: work.title, link: work.link, pdfUrl: work.pdfUrl, body: work.body, author: work.author,
                        categories: work.categories, feedUrl: "https://api.openalex.org/works?search=x", published: work.published)
    check db.storeEntries(cfg, raws) == 3
    let arx = RawEntry(guid: "oai:arXiv.org:2410.01234", title: "An arXiv paper", link: "https://arxiv.org/abs/2410.01234",
                       feedUrl: "https://rss.arxiv.org/rss/cs.SE", body: "text", published: 1_800_000_000)
    check db.storeEntries(cfg, @[arx]) == 0                    # the same paper
    let page = db.loadPage(PageQuery(), 10, 0)
    check page.len == 3
  test "the daemon is not told about OpenAlex feeds and cannot switch them off":
    let db = openRepo(":memory:")
    db.initFeeds()
    discard db.addFeed("https://api.openalex.org/works?search=x", "OA")
    discard db.addFeed("https://a.org/rss", "A")
    check db.feedEntries.len == 1 and db.feedEntries[0].url == "https://a.org/rss"
    discard db.adoptDaemonFeeds(@[])                           # the daemon holds nothing
    var oaOn = false
    for feed in db.listFeeds:
      if isOpenAlexUrl(feed.url): oaOn = feed.enabled
    check oaOn and db.listFeeds.hasOpenAlexFeeds
