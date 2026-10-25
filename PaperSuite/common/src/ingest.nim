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

func parseArxivAt(s: string, start: int): string =
  ## The arXiv id that starts at `start` ("2410.01234v2", "hep-th/9901001"), without the version; "" if none.
  var i = start
  var digits = 0
  while i < s.len and s[i].isDigit and digits < 4: inc i; inc digits
  if digits == 4 and i < s.len and s[i] == '.':                       # new style YYMM.NNNN[N]
    inc i
    let numStart = i
    while i < s.len and s[i].isDigit: inc i
    if i - numStart in 4 .. 5: return s[start ..< i]
    return ""
  i = start                                                           # old style archive[.XX]/YYMMNNN
  while i < s.len and (s[i].isAlphaAscii or s[i] == '-' or s[i] == '.'): inc i
  if i > start and i < s.len and s[i] == '/':
    let slash = i
    inc i
    let numStart = i
    while i < s.len and s[i].isDigit: inc i
    if i - numStart == 7 and slash > start: return s[start ..< i]
  ""

func arxivIdOf*(s: string): string =
  ## Finds an arXiv id in a URL or guid ("https://arxiv.org/abs/2410.01234v2", "oai:arXiv.org:2410.01234v1",
  ## "arXiv:2410.01234"); the version is dropped. "" if there is none.
  let low = s.toLowerAscii
  for marker in ["arxiv.org/abs/", "arxiv.org/pdf/", "arxiv.org:", "arxiv:"]:
    let p = low.find(marker)
    if p >= 0:
      let id = parseArxivAt(s, p + marker.len)
      if id.len > 0: return id

func doiOf*(s: string): string =
  ## First DOI ("10.1145/3600062") in `s`, lower-cased, trailing punctuation removed. "" if none.
  var p = 0
  while true:
    p = s.find("10.", p)
    if p < 0: return ""
    var i = p + 3
    while i < s.len and s[i].isDigit: inc i
    if i - (p + 3) in 4 .. 9 and i < s.len and s[i] == '/' and (p == 0 or not s[p - 1].isAlphaNumeric):
      var e = i + 1
      while e < s.len and s[e] notin {' ', '\t', '\n', '"', '\'', '<', '>', '?', '#'}: inc e
      result = s[p ..< e].strip(leading = false, chars = {'.', ',', ';', ')', ']'}).toLowerAscii
      if result.len > i - p + 1: return
    p += 3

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
  for c in tail & " ":
    if c.isAlphaNumeric or c in {'.', '-'}: cur.add c
    else:
      if cur.len > 0 and cur.count('.') <= 1 and cur[0].isAlphaAscii: cats.add cur
      cur = ""
      if c in {'/', '?', '&'}: break
  if cats.len == 0 and " updates on arxiv" in feedTitle.toLowerAscii:
    let t = feedTitle.splitWhitespace
    if t.len > 0: cats.add t[0]
  cats.join(" ")

func splitAuthorNames*(s: string): seq[string] =
  ## "Jane Smith, Bob Lee and C. D. Roe" -> three names; "Smith, Jane" style is not guessed at.
  var t = s.replace(" and ", ",").replace(" & ", ",").replace(";", ",")
  for part in t.split(','):
    let n = part.strip
    if n.len > 0 and n.len < 80: result.add n

func authorsOf*(author, body: string): seq[string] =
  ## The feed's author element if there is one, else an "Authors: ..." / "Author(s): ..." line of the text.
  if author.strip.len > 0: return splitAuthorNames(author)
  for line in body.splitLines:
    let l = line.strip
    for marker in ["Authors:", "Author(s):", "Author:"]:
      if l.startsWith(marker): return splitAuthorNames(l[marker.len .. ^1])

func isHalLink*(link: string): bool =
  ## A document page of HAL (hal.science, a portal such as inria.hal.science, or the old archives-ouvertes.fr).
  let low = link.toLowerAscii
  let s = low.find("://")
  if s < 0: return false
  let e = low.find('/', s + 3)
  let host = if e < 0: low[s + 3 .. ^1] else: low[s + 3 ..< e]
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
    for c in seg[e + 1 .. ^1]:
      if not c.isDigit: return ""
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
  var p = 0
  let bl = body.toLowerAscii
  while true:
    let e = bl.find(".pdf", p)
    if e < 0: return ""
    var b = e
    while b > 0 and body[b - 1] notin {' ', '\t', '\n', '"', '\'', '<', '>', '('}: dec b
    if body[b ..< e + 4].startsWith("http"): return body[b ..< e + 4]
    p = e + 4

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
  for c in e.categories:
    if c.len > 0 and c notin cats: cats.add c
  let category = if cats.len > 0: cats.join(" ") else: categoryFromFeed(e.feedUrl, e.feedTitle)
  var p = PaperItem(doi: doi, arxivId: arxivId, title: stripHalPrefix(e.title.splitWhitespace.join(" "), e.link), category: category,
                       authors: authorsOf(e.author, e.body),
                       publishedAt: if e.published > 0: e.published else: nowUnix,
                       abstractRaw: cleanAbstract(e.body), pdfUrl: pdfUrlOf(arxivId, doi, e.link, e.body))
  if p.pdfUrl.len == 0: p.pdfUrl = e.pdfUrl
  p.gistSummary = gist(p.abstractRaw)
  p.relevanceScore = scorePaper(cfg, p, nowUnix)
  (identityKey(arxivId, doi, e.guid, e.link, p.title), p)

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

proc addFeed*(db: Db, url, name: string): int64 =
  db.exec("INSERT OR IGNORE INTO feeds (url, name) VALUES (?, ?)", url, name)
  db.exec("UPDATE feeds SET name = ? WHERE url = ? AND name = ''", name, url)
  db.scalarInt("SELECT id FROM feeds WHERE url = ?", url)

proc setFeedEnabled*(db: Db, id: int64, on: bool) = db.exec("UPDATE feeds SET enabled = ? WHERE id = ?", on, id)

proc listFeeds*(db: Db): seq[Feed] =
  for r in db.query("SELECT id, url, name, enabled FROM feeds ORDER BY id"):
    result.add Feed(id: parseBiggestInt(r[0]), url: r[1], name: r[2], enabled: r[3] == "1")

proc feedEntries*(db: Db): seq[FeedEntry] =
  ## The feeds the daemon is told about: OpenAlex addresses are not RSS, the program fetches them itself.
  for f in db.listFeeds:
    if not isOpenAlexUrl(f.url): result.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)

proc adoptDaemonFeeds*(db: Db, list: seq[FeedEntry], keepOn: seq[string] = @[]): bool =
  ## In daemon mode the daemon's list is authoritative: feeds it holds are added, enabled feeds it dropped are
  ## switched off (never deleted: their papers stay). `keepOn`: feeds the daemon has not been told about yet (new
  ## lines of feeds.txt); they stay on, the caller hands the daemon the full list. True if anything changed.
  var local: seq[Feed]                     # OpenAlex feeds are the program's own: the daemon neither holds nor drops them
  for f in db.listFeeds:
    if not isOpenAlexUrl(f.url): local.add f
  let before = local
  var list = list
  for f in local:
    if f.enabled and f.url in keepOn: list.add FeedEntry(url: f.url, name: f.name, enabled: true)
  result = adoptFeedList(local, list,
    urlOf = proc (f: Feed): string = f.url,
    isEnabled = proc (f: Feed): bool = f.enabled,
    setEnabled = proc (f: var Feed, on: bool) = f.enabled = on,
    make = proc (url, name: string): Feed = Feed(url: url, name: name, enabled: true),
    fillName = proc (f: var Feed, name: string): bool =
      if f.name.len == 0 and name.len > 0: f.name = name; true else: false)
  if not result: return
  for f in local:
    if f.id == 0:
      discard db.addFeed(f.url, f.name)
    else:
      for b in before:
        if b.id == f.id and (b.enabled != f.enabled or b.name != f.name):
          db.setFeedEnabled(f.id, f.enabled)
          discard db.addFeed(f.url, f.name)

func feedsFilePath*(dir: string): string = dir / "feeds.txt"

func parseFeedsFile*(text: string): seq[tuple[url, name: string]] =
  for raw in text.splitLines:
    let line = raw.strip
    if line.len == 0 or line[0] == '#': continue
    let sp = line.find({' ', '\t'})
    if sp < 0: result.add (line, "")
    else: result.add (line[0 ..< sp], line[sp + 1 .. ^1].strip)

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
  for r in rows:
    keep.add r.url
    let id = db.addFeed(r.url, r.name)
    db.exec("UPDATE feeds SET name = ? WHERE id = ?", r.name, id)
    db.setFeedEnabled(id, r.enabled)
  for f in before:
    if f.url notin keep: db.removeFeed(f.url)
  result = db.listFeeds != before

proc rewriteFeedsFile*(path: string, rows: seq[FeedRow]) =
  ## feeds.txt follows the list (a removed feed must not come back with the next sync): the comment lines at the top
  ## stay, the feed lines are replaced.
  var head: seq[string]
  if fileExists(path):
    for line in readFile(path).splitLines:
      let l = line.strip
      if l.len > 0 and l[0] != '#': break
      head.add line
  var text = head.join("\n")
  if text.len > 0 and not text.endsWith("\n"): text.add "\n"
  for r in rows: text.add r.url & (if r.name.len > 0: " " & r.name else: "") & "\n"
  createDir(parentDir(path))
  writeFile(path, text)

# ---- own fetch (when no daemon runs) -----------------------------------------------------------------------


proc toEntries*(items: seq[fc.FeedItem], feedUrl: string): seq[RawEntry] =
  for it in items:
    result.add RawEntry(guid: it.guid, title: it.title, link: it.link, feedUrl: feedUrl, feedTitle: it.feedTitle,
                        body: if it.body.len > 0: it.body else: it.summary, author: it.author,
                        categories: it.categories,
                        published: if it.publishedTime.toUnix > 0: it.publishedTime.toUnix else: 0)

# ---- OpenAlex feeds ------------------------------------------------------------------------------------

## The free API has a small daily budget: each OpenAlex feed rests at least 6 hours, longer when there are many (openalex.everySec).

func toRaw(e: OaEntry, feedUrl: string, nowUnix: int64): RawEntry =
  RawEntry(guid: e.guid, title: e.title, link: e.link, pdfUrl: e.pdfUrl, body: e.body, author: e.author,
           categories: e.categories, feedUrl: feedUrl, feedTitle: openalex.feedTitle(feedUrl),
           published: if e.published > 0: min(e.published, nowUnix) else: 0)      # future dates (embargoes) count as now

proc fetchOpenAlex(db: Db, session: HttpSession, cfg: ScoreConfig, watched: seq[Topic], f: Feed, apiKey: string,
                   timeoutMs: int, restSec: int): tuple[asked: bool, added: int] =
  ## One OpenAlex feed, unless it was asked less than `restSec` ago.
  let now = getTime().toUnix
  let metaKey = "openalex_at:" & f.url
  let last = try: parseBiggestInt(db.getMeta(metaKey)) except ValueError: 0'i64
  if now - last < restSec: return
  let resp = httpGet(session, requestUrl(f.url, apiKey), timeoutMs)
  if resp.statusCode == 429: raise newException(IOError, "OpenAlex: daily limit reached (a free key in config.json lifts it)")
  if resp.statusCode != 200: raise newException(IOError, "HTTP " & $resp.statusCode)
  var entries: seq[RawEntry]
  for e in parseWorks(resp.body): entries.add toRaw(e, f.url, now)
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
  for f in feeds:
    if f.enabled and isOpenAlexUrl(f.url): return true

const
  FetchWorkers = 6
  FeedStateFile* = "feedstate.json"   ## next to the repository: ETag / Last-Modified / body hash per feed, so a poll of an unchanged feed costs no parse

proc fetchRssFeeds(db: Db, cfg: ScoreConfig, watched: seq[Topic], feeds: seq[Feed], timeoutMs: int, stateFile: string,
                   report: var FetchReport) =
  ## The enabled RSS/Atom feeds through feedcore's fetchAllAsync (parallel workers, a pause between requests to the
  ## same host, conditional GET, an unchanged body is not parsed again); stored here, one after the other, with `db`.
  var byUrl = initTable[string, Feed]()
  var urls, allUrls: seq[string]
  for f in feeds:
    allUrls.add f.url
    if not f.enabled or isOpenAlexUrl(f.url): continue
    byUrl[f.url] = f
    urls.add f.url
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
  for r in got:
    if not byUrl.hasKey(r.url): continue
    let f = byUrl[r.url]
    states[r.url] = r.newState
    try:
      if not r.ok:
        raise newException(IOError, if r.error.len > 0: r.error else: "not a feed")
      if r.items.len > 0:       # none: unchanged since the last poll (304 or identical body), the repository has it
        report.added += storeEntries(db, cfg, toEntries(r.items, f.url), watched)
    except CatchableError as e:
      inc report.failed
      if report.firstError.len == 0:
        report.firstError = (if f.name.len > 0: f.name else: f.url) & ": " & e.msg.splitLines()[0]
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
    for f in feeds:
      if f.enabled and isOpenAlexUrl(f.url): inc oaCount
    if oaCount == 0: return
    session = openSession(appInfo().userAgent, "")
    let restSec = openalex.everySec(oaCount, openAlexKey.len > 0)
    for f in feeds:
      if not f.enabled or not isOpenAlexUrl(f.url): continue
      try:
        let r = fetchOpenAlex(db, session, cfg, watched, f, openAlexKey, timeoutMs, restSec)
        if r.asked: inc result.fetched
        result.added += r.added
      except CatchableError as e:
        inc result.failed
        if result.firstError.len == 0:
          result.firstError = (if f.name.len > 0: f.name else: f.url) & ": " & e.msg.splitLines()[0]
  except CatchableError as e:
    result.failed = max(result.failed, 1)
    if result.firstError.len == 0: result.firstError = e.msg.splitLines()[0]
  finally:
    if session != nil: closeSession(session)
