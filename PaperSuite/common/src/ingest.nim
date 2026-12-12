## Stage 1: ingestion. A feed entry (a row the feed daemon delivered into feeds.db, or an item of the program's own
## fetch) becomes a `PaperItem`: arXiv id, DOI, authors, categories and a PDF link are pulled out of the entry, the
## paper is scored and its gist is made, then it is stored (duplicates and new versions merge by identity).
##
## What a daemon row carries is only title, url, guid, summary and content, so for those authors and categories
## come from the text ("Authors: ..." lines) and from the feed URL / title (`rss.arxiv.org/rss/cs.SE`). The own
## fetch also sees the feed's author and category elements.
import std/[os, sequtils, strutils, tables, times, sets]
import feedcore/[http, statestore]
import feedcore/types as fc
import feedcore/feedrules
from feedcore/fetcher import customFeedCheck, FeedCheckHook, FetchPolicy, fetchAllAsync, pollResults
import openalex
import feedadapter, feedbackend, feedsdb
import appinfo, db/[paper_repo, winsqlite]
import engine/[scorer, summarizer]
import types, topics

proc daemonAppId*(): string = appInfo().daemonAppId

type
  RawEntry* = object
    guid*, title*, link*, body*, feedUrl*, feedTitle*, author*: string
    categories*: seq[string]
    published*: int64            ## Unix time, 0 = unknown (the fetch time is used)
    pdfUrl*: string              ## a PDF link the source gave (used when no rule derives one)

  FetchReport* = object
    added*, failed*, fetched*: int
    firstError*: string

# ---- identity and metadata (pure) ------------------------------------------------------------------------

func parseArxivAt(text: string, start: int): string =
  ## The arXiv id that starts at `start` ("2410.01234v2", "hep-th/9901001"), without the version; "" if none.
  var i = start
  var digits = 0
  while i < text.len and text[i].isDigit and digits < 4: inc i; inc digits
  if digits == 4 and i < text.len and text[i] == '.':                       # new style YYMM.NNNN[N]
    inc i
    let numStart = i
    while i < text.len and text[i].isDigit: inc i
    if i - numStart in 4 .. 5: return text[start ..< i]
    return ""
  i = start                                                           # old style archive[.XX]/YYMMNNN
  while i < text.len and (text[i].isAlphaAscii or text[i] == '-' or text[i] == '.'): inc i
  if i > start and i < text.len and text[i] == '/':
    let slash = i
    inc i
    let numStart = i
    while i < text.len and text[i].isDigit: inc i
    if i - numStart == 7 and slash > start: return text[start ..< i]
  ""

func arxivIdOf*(text: string): string =
  ## Finds an arXiv id in a URL or guid ("https://arxiv.org/abs/2410.01234v2", "oai:arXiv.org:2410.01234v1",
  ## "arXiv:2410.01234"); the version is dropped. "" if there is none.
  let low = text.toLowerAscii
  for marker in ["arxiv.org/abs/", "arxiv.org/pdf/", "arxiv.org:", "arxiv:"]:
    let position = low.find(marker)
    if position >= 0:
      let id = parseArxivAt(text, position + marker.len)
      if id.len > 0: return id

func doiOf*(text: string): string =
  ## First DOI ("10.1145/3600062") in `s`, lower-cased, trailing punctuation removed. "" if none.
  var position = 0
  while true:
    position = text.find("10.", position)
    if position < 0: return ""
    var i = position + 3
    while i < text.len and text[i].isDigit: inc i
    if i - (position + 3) in 4 .. 9 and i < text.len and text[i] == '/' and (position == 0 or not text[position - 1].isAlphaNumeric):
      var e = i + 1
      while e < text.len and text[e] notin {' ', '\t', '\n', '"', '\'', '<', '>', '?', '#'}: inc e
      result = text[position ..< e].strip(leading = false, chars = {'.', ',', ';', ')', ']'}).toLowerAscii
      if result.len > i - position + 1: return
    position += 3

func categoryFromFeed*(feedUrl, feedTitle: string): string =
  ## "https://rss.arxiv.org/rss/cs.SE+cs.PL" -> "cs.SE cs.PL"; "...query?search_query=cat:cs.SE" -> "cs.SE";
  ## the title "cs.SE updates on arXiv.org" -> "cs.SE". "" if the feed names none.
  let low = feedUrl.toLowerAscii
  if "archives-ouvertes.fr/search" in low:         # HAL query feed: "hal", plus the language filter ("hal.de")
    let k = low.find("language_s:")
    if k >= 0 and k + 13 <= low.len and low[k + 11 .. k + 12].allCharsInSet({'a' .. 'z'}): return "hal." & low[k + 11 .. k + 12]
    return "hal"
  var tail = ""
  if "arxiv.org/rss/" in low: tail = feedUrl[low.find("arxiv.org/rss/") + 14 .. ^1]
  elif "cat:" in low: tail = feedUrl[low.find("cat:") + 4 .. ^1]
  var cats: seq[string]
  var cur = ""
  for character in tail & " ":
    if character.isAlphaNumeric or character in {'.', '-'}: cur.add character
    else:
      if cur.len > 0 and cur.count('.') <= 1 and cur[0].isAlphaAscii: cats.add cur
      cur = ""
      if character in {'/', '?', '&'}: break
  if cats.len == 0 and " updates on arxiv" in feedTitle.toLowerAscii:
    let titleWords = feedTitle.splitWhitespace
    if titleWords.len > 0: cats.add titleWords[0]
  cats.join(" ")

func splitAuthorNames*(text: string): seq[string] =
  ## "Jane Smith, Bob Lee and C. D. Roe" -> three names; "Smith, Jane" style is not guessed at.
  var normalized = text.replace(" and ", ",").replace(" & ", ",").replace(";", ",")
  for part in normalized.split(','):
    let n = part.strip
    if n.len > 0 and n.len < 80: result.add n

func authorsOf*(author, body: string): seq[string] =
  ## The feed's author element if there is one, else an "Authors: ..." / "Author(s): ..." line of the text.
  if author.strip.len > 0: return splitAuthorNames(author)
  for line in body.splitLines:
    let trimmed = line.strip
    for marker in ["Authors:", "Author(s):", "Author:"]:
      if trimmed.startsWith(marker): return splitAuthorNames(trimmed[marker.len .. ^1])

func isHalLink*(link: string): bool =
  ## A document page of HAL (hal.science, a portal such as inria.hal.science, or the old archives-ouvertes.fr).
  let low = link.toLowerAscii
  let text = low.find("://")
  if text < 0: return false
  let e = low.find('/', text + 3)
  let host = if e < 0: low[text + 3 .. ^1] else: low[text + 3 ..< e]
  host.endsWith("hal.science") or host.endsWith("archives-ouvertes.fr")

func halIdOf*(link: string): string =
  ## "https://hal.science/hal-05727825v4" -> "hal-05727825" (the version is dropped, so v1 and v4 are one
  ## paper); "" for anything that is not a HAL document page.
  if not isHalLink(link): return ""
  var seg = link.split('?')[0].strip(leading = false, chars = {'/'})
  seg = seg[seg.rfind('/') + 1 .. ^1]
  if seg.endsWith("/document"): return ""
  let dash = seg.rfind('-')
  if dash <= 0 or dash == seg.high: return ""
  var e = dash + 1
  while e < seg.len and seg[e].isDigit: inc e
  if e == dash + 1: return ""                      # no digits after the dash
  if e < seg.len:                                  # an optional version "v<digits>" may follow, nothing else
    if seg[e] != 'v' or e + 1 >= seg.len: return ""
    for character in seg[e + 1 .. ^1]:
      if not character.isDigit: return ""
  seg[0 ..< e]

func stripHalPrefix*(title, link: string): string =
  ## HAL feeds put the document id in front of the title: "[hal-05727825] Eine direkte Beziehung ..."
  if isHalLink(link) and title.startsWith("[") and title.find(']') in 5 .. 40 and title.find('-') in 1 ..< title.find(']'):
    title[title.find(']') + 1 .. ^1].strip
  else: title

func pdfUrlOf*(arxivId, doi, link, body: string): string =
  ## arXiv: the canonical PDF URL; HAL: the document page + "/document"; bioRxiv/medRxiv: the article URL +
  ## ".full.pdf"; Frontiers, PLOS, eLife, Copernicus: from the DOI; a link that already ends in .pdf; else the first .pdf link in the text. "" if nothing is known
  ## (the paper then has no vault copy).
  if arxivId.len > 0: return "https://arxiv.org/pdf/" & arxivId
  let low = link.toLowerAscii
  if low.endsWith(".pdf"): return link
  if halIdOf(link).len > 0: return link.split('?')[0].strip(leading = false, chars = {'/'}) & "/document"
  if ("biorxiv.org/content/" in low or "medrxiv.org/content/" in low) and not low.endsWith(".full.pdf"):
    return link.split('?')[0].strip(leading = false, chars = {'/'}) & ".full.pdf"
  if doi.startsWith("10.3389/"):                   # Frontiers
    return "https://www.frontiersin.org/articles/" & doi & "/pdf"
  if doi.toLowerAscii.startsWith("10.7554/elife."):  # eLife: version 1 of the article (always there)
    let n = doi[14 .. ^1]
    if n.len > 0 and n.allCharsInSet(Digits): return "https://cdn.elifesciences.org/articles/" & n & "/elife-" & n & "-v1.pdf"
  if doi.startsWith("10.5194/"):                    # Copernicus: 10.5194/acp-26-14655-2026
    let parts = doi[8 .. ^1].split('-')
    if parts.len == 4 and parts[0].len > 0 and parts[1 .. 3].allIt(it.len > 0 and it.allCharsInSet(Digits)):
      let j = parts[0]
      return "https://" & j & ".copernicus.org/articles/" & parts[1] & "/" & parts[2] & "/" & parts[3] & "/" & doi[8 .. ^1] & ".pdf"
  if doi.startsWith("10.1371/journal.p"):           # PLOS journals: the code in the DOI names the journal
    const plos = {"pone": "plosone", "pclm": "climate", "pcbi": "ploscompbiol", "pbio": "plosbiology",
                  "pmed": "plosmedicine", "pgen": "plosgenetics", "ppat": "plospathogens", "pntd": "plosntds"}
    let code = doi[16 ..< min(doi.len, 20)]
    for (c, journal) in plos:
      if code == c: return "https://journals.plos.org/" & journal & "/article/file?id=" & doi & "&type=printable"
  var position = 0
  let bodyLower = body.toLowerAscii
  while true:
    let e = bodyLower.find(".pdf", position)
    if e < 0: return ""
    var b = e
    while b > 0 and body[b - 1] notin {' ', '\t', '\n', '"', '\'', '<', '>', '('}: dec b
    if body[b ..< e + 4].startsWith("http"): return body[b ..< e + 4]
    position = e + 4

func identityKey*(arxivId, doi, guid, link, title: string): string =
  ## What makes two entries the same paper: arXiv id, else DOI, else guid / link / title.
  if arxivId.len > 0: "arxiv:" & arxivId.toLowerAscii
  elif doi.len > 0: "doi:" & doi
  elif halIdOf(link).len > 0: "hal:" & halIdOf(link)       # new HAL versions replace the old one
  elif guid.len > 0: "guid:" & guid
  elif link.len > 0: "url:" & link
  else: "title:" & title.toLowerAscii

proc toPaper*(e: RawEntry, cfg: ScoreConfig, nowUnix: int64): tuple[key: string, paper: PaperItem] =
  let idText = e.guid & " " & e.link
  let arxivId = arxivIdOf(idText)
  var doi = doiOf(idText)
  if doi.len == 0 and arxivId.len == 0: doi = doiOf(e.body)      # a DOI in the text, only for non-arXiv entries
  # the paper's own categories (primary first) win; the feed it came from is only the fallback (daemon rows carry none)
  var cats: seq[string]
  for character in e.categories:
    if character.len > 0 and character notin cats: cats.add character
  let category = if cats.len > 0: cats.join(" ") else: categoryFromFeed(e.feedUrl, e.feedTitle)
  var paper = PaperItem(doi: doi, arxivId: arxivId, title: stripHalPrefix(e.title.splitWhitespace.join(" "), e.link), category: category,
                       authors: authorsOf(e.author, e.body),
                       publishedAt: if e.published > 0: e.published else: nowUnix,
                       abstractRaw: cleanAbstract(e.body), pdfUrl: pdfUrlOf(arxivId, doi, e.link, e.body))
  if paper.pdfUrl.len == 0: paper.pdfUrl = e.pdfUrl
  paper.gistSummary = gist(paper.abstractRaw)
  paper.relevanceScore = scorePaper(cfg, paper, nowUnix)
  (identityKey(arxivId, doi, e.guid, e.link, paper.title), paper)

# ---- storing ---------------------------------------------------------------------------------------------

proc storeEntries*(db: Db, cfg: ScoreConfig, entries: seq[RawEntry], watched: seq[Topic] = @[]): int =
  ## Scores, summarizes and stores the entries in one transaction; returns the number of new papers. Papers that match
  ## a watched topic are recorded as unseen matches.
  let now = getTime().toUnix
  db.execScript("BEGIN;")
  try:
    for e in entries:
      if e.title.len == 0 or (e.link.len == 0 and e.guid.len == 0): continue
      let (key, p) = toPaper(e, cfg, now)
      let (id, isNew) = upsertPaper(db, key, p, now)
      if isNew: inc result
      let hits = matchTopics(watched, p.title, p.abstractRaw, p.category)
      if hits.len > 0: db.setWatch(id, hits, false)
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc toEntry*(row: DbArticle): RawEntry =
  RawEntry(guid: row.guid, title: row.title, link: row.url, feedUrl: row.feedUrl, feedTitle: row.feedTitle,
           body: if row.content.len > 0: row.content else: row.summary,
           published: if row.publishedAt > 0: row.publishedAt else: row.fetchedAt)

proc ingestDaemonRows*(db: Db, cfg: ScoreConfig, rows: seq[DbArticle], watched: seq[Topic] = @[]): int =
  var entries: seq[RawEntry]
  for row in rows: entries.add toEntry(row)
  storeEntries(db, cfg, entries, watched)

# ---- the feed list: feeds.txt <-> own table <-> daemon ----------------------------------------------------

const
  FeedsSchema = """
    CREATE TABLE IF NOT EXISTS feeds (
      id INTEGER PRIMARY KEY,
      url TEXT NOT NULL UNIQUE,
      name TEXT NOT NULL DEFAULT '',
      enabled INTEGER NOT NULL DEFAULT 1
    );"""
  DefaultFeeds* = """# Paper feeds: one feed per line, optionally followed by a name. Lines starting with # are ignored.
# arXiv:      https://rss.arxiv.org/rss/<category>[+<category>...]      e.g. cs.SE, cs.PL, cs.CR, cs.DB
# bioRxiv:    https://connect.biorxiv.org/biorxiv_xml.php?subject=<subject>
# PLOS ONE:  http://feeds.plos.org/plosone/PLoSONE   (all subjects; PDF from the DOI)
# eLife:     https://elifesciences.org/rss/recent.xml
# Copernicus: https://<journal>.copernicus.org/xml/rss2_0.xml   e.g. acp, gmd, tc, bg
# Frontiers:  https://www.frontiersin.org/journals/<journal-slug>/rss   e.g. artificial-intelligence (PDF from the DOI)
# OpenAlex:   https://api.openalex.org/works?search=<words>   (any search; JSON API, fetched by the program itself, every 6+ hours)
# PubMed:     the RSS link of a saved search (PubMed -> Create RSS)
# HAL (German-language preprints / working papers; spaces in the query must be written as %20):
#   https://api.archives-ouvertes.fr/search/?q=*:*&fq=language_s:de&fq=docType_s:UNDEFINED&rows=30&sort=submittedDate_tdate%20desc&wt=rss
#   narrow it to computer science / engineering with  &fq=domain_s:(0.info%20OR%200.spi)  (humanities papers carry the tag too)
https://rss.arxiv.org/rss/cs.SE+cs.PL
https://rss.arxiv.org/rss/cs.CR+cs.DB
"""

type Feed* = object
  id*: int64
  url*, name*: string
  enabled*: bool

proc initFeeds*(db: Db) = db.execScript(FeedsSchema)

proc addFeed*(db: Db, rawUrl, name: string): int64 =
  let url = stripUtmSource(rawUrl)
  db.exec("INSERT OR IGNORE INTO feeds (url, name) VALUES (?, ?)", url, name)
  db.exec("UPDATE feeds SET name = ? WHERE url = ? AND name = ''", name, url)
  db.scalarInt("SELECT id FROM feeds WHERE url = ?", url)

proc setFeedEnabled*(db: Db, id: int64, enabled: bool) = db.exec("UPDATE feeds SET enabled = ? WHERE id = ?", enabled, id)

proc listFeeds*(db: Db): seq[Feed] =
  for row in db.query("SELECT id, url, name, enabled FROM feeds ORDER BY id"):
    result.add Feed(id: parseBiggestInt(row[0]), url: row[1], name: row[2], enabled: row[3] == "1")

proc feedEntries*(db: Db): seq[FeedEntry] =
  ## The feeds the daemon is told about: OpenAlex addresses are not RSS, the program fetches them itself.
  for feed in db.listFeeds:
    if not isOpenAlexUrl(feed.url): result.add FeedEntry(url: feed.url, name: feed.name, enabled: feed.enabled)

proc adoptDaemonFeeds*(db: Db, list: seq[FeedEntry], keepOn: seq[string] = @[]): bool =
  ## In daemon mode the daemon's list is authoritative: feeds it holds are added, enabled feeds it dropped are
  ## switched off (never deleted: their papers stay). `keepOn`: feeds the daemon has not been told about yet (new
  ## lines of feeds.txt); they stay on, the caller hands the daemon the full list. True if anything changed.
  var local: seq[Feed]                     # OpenAlex feeds are the program's own: the daemon neither holds nor drops them
  for feed in db.listFeeds:
    if not isOpenAlexUrl(feed.url): local.add feed
  let before = local
  var list = list
  for feed in local:
    if feed.enabled and feed.url in keepOn: list.add FeedEntry(url: feed.url, name: feed.name, enabled: true)
  result = adoptFeedList(local, list,
    urlOf = proc (feed: Feed): string = feed.url,
    isEnabled = proc (feed: Feed): bool = feed.enabled,
    setEnabled = proc (feed: var Feed, enabled: bool) = feed.enabled = enabled,
    make = proc (url, name: string): Feed = Feed(url: url, name: name, enabled: true),
    fillName = proc (feed: var Feed, name: string): bool =
      if feed.name.len == 0 and name.len > 0: feed.name = name; true else: false)
  if not result: return
  for feed in local:
    if feed.id == 0:
      discard db.addFeed(feed.url, feed.name)
    else:
      for b in before:
        if b.id == feed.id and (b.enabled != feed.enabled or b.name != feed.name):
          db.setFeedEnabled(feed.id, feed.enabled)
          discard db.addFeed(feed.url, feed.name)

func feedsFilePath*(dir: string): string = dir / "feeds.txt"

func parseFeedsFile*(text: string): seq[tuple[url, name: string]] =
  for raw in text.splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    let space = line.find({' ', '\t'})
    if space < 0: result.add (line, "")
    else: result.add (line[0 ..< space], line[space + 1 .. ^1].strip)

proc syncFeedsFile*(db: Db, path: string): seq[string] =
  ## Adds the feeds of feeds.txt that are not tracked yet (the file is created with examples on first run);
  ## returns their addresses. Removing a line does not drop a feed.
  if not fileExists(path):
    createDir(parentDir(path))
    writeFile(path, DefaultFeeds)
  for (url, name) in parseFeedsFile(readFile(path)):
    if not (url.startsWith("http://") or url.startsWith("https://")): continue
    let known = db.scalarInt("SELECT COUNT(*) FROM feeds WHERE url = ?", url) > 0
    discard db.addFeed(url, name)
    if not known: result.add url

proc removeFeed*(db: Db, url: string) =
  ## The feed is no longer fetched; its papers stay.
  db.exec("DELETE FROM feeds WHERE url = ?", url)

proc applyFeedList*(db: Db, rows: seq[FeedRow]): bool =
  ## Makes the feed table equal to the list of the feed editor: new addresses are added, names and the on/off state
  ## follow the rows, addresses that are not in the list any more are removed. True if anything changed.
  let before = db.listFeeds
  var keep: seq[string]
  for row in rows:
    keep.add row.url
    let id = db.addFeed(row.url, row.name)
    db.exec("UPDATE feeds SET name = ? WHERE id = ?", row.name, id)
    db.setFeedEnabled(id, row.enabled)
  for feed in before:
    if feed.url notin keep: db.removeFeed(feed.url)
  result = db.listFeeds != before

proc rewriteFeedsFile*(path: string, rows: seq[FeedRow]) =
  ## feeds.txt follows the list (a removed feed must not come back with the next sync): the comment lines at the top
  ## stay, the feed lines are replaced.
  var head: seq[string]
  if fileExists(path):
    for line in readFile(path).splitLines:
      let trimmed = line.strip
      if trimmed.len > 0 and trimmed[0] != '#': break
      head.add line
  var text = head.join("\n")
  if text.len > 0 and not text.endsWith("\n"): text.add "\n"
  for row in rows: text.add row.url & (if row.name.len > 0: " " & row.name else: "") & "\n"
  createDir(parentDir(path))
  writeFile(path, text)

# ---- own fetch (when no daemon runs) -----------------------------------------------------------------------


proc toEntries*(items: seq[fc.FeedItem], feedUrl: string): seq[RawEntry] =
  for item in items:
    result.add RawEntry(guid: item.guid, title: item.title, link: item.link, feedUrl: feedUrl, feedTitle: item.feedTitle,
                        body: if item.body.len > 0: item.body else: item.summary, author: item.author,
                        categories: item.categories,
                        published: if item.publishedTime.toUnix > 0: item.publishedTime.toUnix else: 0)

# ---- OpenAlex feeds ------------------------------------------------------------------------------------

## The free API has a small daily budget: each OpenAlex feed rests at least 6 hours, longer when there are many (openalex.everySec).

func toRaw(e: OaEntry, feedUrl: string, nowUnix: int64): RawEntry =
  RawEntry(guid: e.guid, title: e.title, link: e.link, pdfUrl: e.pdfUrl, body: e.body, author: e.author,
           categories: e.categories, feedUrl: feedUrl, feedTitle: openalex.feedTitle(feedUrl),
           published: if e.published > 0: min(e.published, nowUnix) else: 0)      # future dates (embargoes) count as now

proc fetchOpenAlex(db: Db, session: HttpSession, cfg: ScoreConfig, watched: seq[Topic], feed: Feed, apiKey: string,
                   timeoutMs: int, restSec: int): tuple[asked: bool, added: int] =
  ## One OpenAlex feed, unless it was asked less than `restSec` ago.
  let now = getTime().toUnix
  let metaKey = "openalex_at:" & feed.url
  let last = try: parseBiggestInt(db.getMeta(metaKey)) except ValueError: 0'i64
  if now - last < restSec: return
  let resp = httpGet(session, requestUrl(feed.url, apiKey), timeoutMs)
  if resp.statusCode == 429: raise newException(IOError, "OpenAlex: daily limit reached (a free key in config.json lifts it)")
  if resp.statusCode != 200: raise newException(IOError, "HTTP " & $resp.statusCode)
  var entries: seq[RawEntry]
  for e in parseWorks(resp.body): entries.add toRaw(e, feed.url, now)
  result = (true, storeEntries(db, cfg, entries, watched))
  db.setMeta(metaKey, $now)

var oaKey: string          ## set once by the program (installFeedCheck), read by the check hook

proc checkOpenAlex(url: string): tuple[handled: bool, status, title: string] {.nimcall.} =
  ## The feed editor's check for an OpenAlex address: one result must come back and parse.
  if not isOpenAlexUrl(url): return
  result.handled = true
  var session: HttpSession
  try:
    {.cast(gcsafe).}:
      session = openSession(appInfo().userAgent, "")
      let resp = httpGet(session, requestUrl(url, oaKey, perPage = 1), 10_000)
      if resp.statusCode != 200:
        result.status = (if resp.statusCode == 429: "429 Too Many Requests" else: "HTTP " & $resp.statusCode)
      else:
        discard parseWorks(resp.body)
        result.status = "OK"
        result.title = openalex.feedTitle(url)
  except TransportError:
    result.status = "Connection failed"
  except CatchableError:
    result.status = "Not a valid feed"
  finally:
    if session != nil: closeSession(session)

proc installFeedCheck*(openAlexKey: string) =
  ## Lets the feed editors accept OpenAlex addresses.
  oaKey = openAlexKey
  customFeedCheck = checkOpenAlex

func hasOpenAlexFeeds*(feeds: seq[Feed]): bool =
  for feed in feeds:
    if feed.enabled and isOpenAlexUrl(feed.url): return true

const
  FetchWorkers = 6
  FeedStateFile* = "feedstate.json"   ## next to the repository: ETag / Last-Modified / body hash per feed, so a poll of an unchanged feed costs no parse

proc fetchRssFeeds(db: Db, cfg: ScoreConfig, watched: seq[Topic], feeds: seq[Feed], timeoutMs: int, stateFile: string,
                   report: var FetchReport) =
  ## The enabled RSS/Atom feeds through feedcore's fetchAllAsync (parallel workers, a pause between requests to the
  ## same host, conditional GET, an unchanged body is not parsed again); stored here, one after the other, with `db`.
  var byUrl = initTable[string, Feed]()
  var urls, allUrls: seq[string]
  for feed in feeds:
    allUrls.add feed.url
    if not feed.enabled or isOpenAlexUrl(feed.url): continue
    byUrl[feed.url] = feed
    urls.add feed.url
  if urls.len == 0: return
  report.fetched += urls.len
  var states = if stateFile.len > 0: loadFeedStates(stateFile) else: initTable[string, fc.FeedState]()
  if db.scalarInt("SELECT COUNT(*) FROM papers") == 0:
    for url in urls:                    # an emptied repository must be filled again, not answered "not modified"
      if states.hasKey(url):
        states[url].etag = ""
        states[url].lastModified = ""
        states[url].bodyHash = 0
  let timeoutSec = max(1, timeoutMs div 1000)
  let policy = FetchPolicy(timeoutSec: timeoutSec, maxItemsPerFeed: 0, maxAgeSeconds: 0, bypassSchedule: true,
                           bypassDisabled: true, notFoundThreshold: 3, baseIntervalSec: 900,
                           userAgent: appInfo().userAgent, proxy: "", maxWorkers: FetchWorkers, jitterPercent: 0)
  if not fetchAllAsync(urls, states, initHashSet[string](), policy):
    report.failed += 1
    if report.firstError.len == 0: report.firstError = "a fetch is already running"
    return
  var got: seq[fc.FeedResult]
  let deadline = getTime() + initDuration(seconds = max(60, urls.len * timeoutSec))
  while true:
    let polled = pollResults()
    if polled.ready:
      got = polled.results
      break
    if getTime() > deadline:
      report.failed += urls.len
      if report.firstError.len == 0: report.firstError = "fetch did not finish in time"
      return
    sleep(50)
  for row in got:
    if not byUrl.hasKey(row.url): continue
    let feed = byUrl[row.url]
    states[row.url] = row.newState
    try:
      if not row.ok:
        raise newException(IOError, if row.error.len > 0: row.error else: "not a feed")
      if row.items.len > 0:       # none: unchanged since the last poll (304 or identical body), the repository has it
        report.added += storeEntries(db, cfg, toEntries(row.items, feed.url), watched)
    except CatchableError as e:
      inc report.failed
      if report.firstError.len == 0:
        report.firstError = (if feed.name.len > 0: feed.name else: feed.url) & ": " & e.msg.splitLines()[0]
  if stateFile.len > 0:
    try: saveFeedStates(pruneFeedStates(states, allUrls), stateFile)
    except CatchableError: discard   # only a cache

proc fetchAll*(db: Db, cfg: ScoreConfig, watched: seq[Topic] = @[], timeoutMs = 15_000, openAlexKey = "",
               onlyOpenAlex = false, stateFile = ""): FetchReport =
  ## Fetches every enabled feed: the RSS/Atom ones in parallel (fetchRssFeeds), then the OpenAlex ones one by one over
  ## one WinHTTP session (their rate limit is the point). Runs on a worker thread with its own `db`.
  ## `onlyOpenAlex`: only the OpenAlex feeds (with the feed daemon running it fetches the RSS feeds).
  ## `stateFile` ("" = none): where the RSS feeds' HTTP state is kept between runs.
  let feeds = db.listFeeds
  if not onlyOpenAlex:
    try: fetchRssFeeds(db, cfg, watched, feeds, timeoutMs, stateFile, result)
    except CatchableError as e:
      result.failed = max(result.failed, 1)
      if result.firstError.len == 0: result.firstError = e.msg.splitLines()[0]
  var session: HttpSession
  try:
    var oaCount = 0
    for feed in feeds:
      if feed.enabled and isOpenAlexUrl(feed.url): inc oaCount
    if oaCount == 0: return
    session = openSession(appInfo().userAgent, "")
    let restSec = openalex.everySec(oaCount, openAlexKey.len > 0)
    for feed in feeds:
      if not feed.enabled or not isOpenAlexUrl(feed.url): continue
      try:
        let row = fetchOpenAlex(db, session, cfg, watched, feed, openAlexKey, timeoutMs, restSec)
        if row.asked: inc result.fetched
        result.added += row.added
      except CatchableError as e:
        inc result.failed
        if result.firstError.len == 0:
          result.firstError = (if feed.name.len > 0: feed.name else: feed.url) & ": " & e.msg.splitLines()[0]
  except CatchableError as e:
    result.failed = max(result.failed, 1)
    if result.firstError.len == 0: result.firstError = e.msg.splitLines()[0]
  finally:
    if session != nil: closeSession(session)
