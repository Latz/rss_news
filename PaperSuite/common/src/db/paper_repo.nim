## The paper repository: PaperRadar's own SQLite database (WAL mode, `papers` with the columns of the spec, plus an
## FTS5 index over title, authors, DOI and arXiv id). The feed daemon's `feeds.db` is only the source; everything the
## grid shows comes from here, through limit/offset windows, so memory does not grow with the archive.
##
## List queries leave `abstractRaw` and `gistSummary` empty (the grid does not need them); `loadDetail` has them.
import std/strutils
import winsqlite, ../types, ../topics, ../engine/scorer
export winsqlite.Db, winsqlite.DbError, winsqlite.openDb, winsqlite.close, winsqlite.execScript

const
  AuthorSep = "; "
  Schema = """
    CREATE TABLE IF NOT EXISTS papers (
      id INTEGER PRIMARY KEY,
      key TEXT NOT NULL UNIQUE,
      doi TEXT NOT NULL DEFAULT '',
      arxiv_id TEXT NOT NULL DEFAULT '',
      title TEXT NOT NULL,
      authors TEXT NOT NULL DEFAULT '',
      category TEXT NOT NULL DEFAULT '',
      published_at INTEGER NOT NULL,
      fetched_at INTEGER NOT NULL,
      abstract_raw TEXT NOT NULL DEFAULT '',
      gist TEXT NOT NULL DEFAULT '',
      pdf_url TEXT NOT NULL DEFAULT '',
      local_pdf_path TEXT NOT NULL DEFAULT '',
      relevance_score REAL NOT NULL DEFAULT 0,
      is_pdf_downloaded INTEGER NOT NULL DEFAULT 0,
      download_failures INTEGER NOT NULL DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS topics (
      name TEXT PRIMARY KEY COLLATE NOCASE,
      terms TEXT NOT NULL,
      category TEXT NOT NULL DEFAULT ''
    );
    CREATE TABLE IF NOT EXISTS watch (
      paper_id INTEGER NOT NULL,
      topic TEXT NOT NULL COLLATE NOCASE,
      seen INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (paper_id, topic)
    );
    CREATE INDEX IF NOT EXISTS watch_topic ON watch(topic, seen);
    CREATE INDEX IF NOT EXISTS papers_published ON papers(published_at DESC, id DESC);
    CREATE INDEX IF NOT EXISTS papers_score ON papers(relevance_score);
    CREATE VIRTUAL TABLE IF NOT EXISTS papers_fts USING fts5(
      title, authors, doi, arxiv_id, content='papers', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
    CREATE TRIGGER IF NOT EXISTS papers_ai AFTER INSERT ON papers BEGIN
      INSERT INTO papers_fts(rowid, title, authors, doi, arxiv_id) VALUES (new.id, new.title, new.authors, new.doi, new.arxiv_id);
    END;
    CREATE TRIGGER IF NOT EXISTS papers_ad AFTER DELETE ON papers BEGIN
      INSERT INTO papers_fts(papers_fts, rowid, title, authors, doi, arxiv_id) VALUES ('delete', old.id, old.title, old.authors, old.doi, old.arxiv_id);
    END;
    CREATE TRIGGER IF NOT EXISTS papers_au AFTER UPDATE OF title, authors, doi, arxiv_id ON papers BEGIN
      INSERT INTO papers_fts(papers_fts, rowid, title, authors, doi, arxiv_id) VALUES ('delete', old.id, old.title, old.authors, old.doi, old.arxiv_id);
      INSERT INTO papers_fts(rowid, title, authors, doi, arxiv_id) VALUES (new.id, new.title, new.authors, new.doi, new.arxiv_id);
    END;
  """
  ListColumns = "id, doi, arxiv_id, title, authors, category, published_at, pdf_url, local_pdf_path, " &
                "relevance_score, is_pdf_downloaded, " &
                "EXISTS(SELECT 1 FROM watch w WHERE w.paper_id = papers.id AND w.seen = 0)"

type
  SortOrder* = enum
    soNewest, soBest          ## publication date, or relevance score (then date)

  PageQuery* = object
    minScore*: float32
    text*: string              ## what the user typed after "/" (see `ftsQuery`)
    category*: string          ## "" = every category
    topic*: string             ## "" = no topic filter, "*" = any watched topic, else a topic name
    onlyPdf*: bool             ## only papers whose PDF is in the vault
    onlyNew*: bool             ## only papers matching a watched topic that were not looked at yet
    sort*: SortOrder

proc openRepo*(path: string): Db =
  result = openDb(path)
  result.execScript(Schema)

func ftsQuery*(user: string): string =
  ## User text -> FTS5 MATCH expression: every word must match. Plain words match as prefixes ("fuzz" finds
  ## "fuzzing"); words with punctuation (a DOI, "cs.SE") become a phrase. Operators, quotes and column filters
  ## typed by the user are neutralized. "" when nothing searchable is left.
  var terms: seq[string]
  for raw in user.splitWhitespace:
    var w = raw.replace("\"", "")
    if w.len == 0: continue
    var plain = true
    var hasAlnum = false
    for character in w:
      if character in {'a'..'z', 'A'..'Z', '0'..'9'} or character.ord >= 128: hasAlnum = true
      else: plain = false
    if not hasAlnum: continue
    terms.add (if plain: "\"" & w & "\"*" else: "\"" & w & "\"")
  terms.join(" ")

func splitAuthors(text: string): seq[string] =
  if text.len == 0: return
  for author in text.split(AuthorSep):
    if author.len > 0: result.add author

func mergeTokens(first, second: string): string =
  ## Space-separated token lists, `a` first, no duplicates ("cs.SE" + "cs.PL cs.SE" -> "cs.SE cs.PL").
  var toks = first.splitWhitespace
  for token in second.splitWhitespace:
    if token notin toks: toks.add token
  toks.join(" ")

proc toList(row: Row): PaperItem =
  PaperItem(id: parseBiggestInt(row[0]), doi: row[1], arxivId: row[2], title: row[3], authors: splitAuthors(row[4]),
            category: row[5], publishedAt: parseBiggestInt(row[6]), pdfUrl: row[7], localPdfPath: row[8],
            relevanceScore: float32(parseFloat(row[9])), isPdfDownloaded: row[10] == "1", watchNew: row[11] == "1")

proc where(query: PageQuery, args: var seq[DbVal]): string =
  result = " WHERE relevance_score >= ?"
  args.add dbv(query.minScore)
  let fts = ftsQuery(query.text)
  if fts.len > 0:
    result.add " AND id IN (SELECT rowid FROM papers_fts WHERE papers_fts MATCH ?)"
    args.add dbv(fts)
  if query.category.len > 0:
    result.add " AND instr(' ' || category || ' ', ' ' || ? || ' ') > 0"
    args.add dbv(query.category)
  if query.topic == "*":
    result.add " AND id IN (SELECT paper_id FROM watch)"
  elif query.topic.len > 0:
    result.add " AND id IN (SELECT paper_id FROM watch WHERE topic = ?)"
    args.add dbv(query.topic)
  if query.onlyPdf: result.add " AND is_pdf_downloaded = 1"
  if query.onlyNew: result.add " AND id IN (SELECT paper_id FROM watch WHERE seen = 0)"

proc countPapers*(db: Db, query: PageQuery): int =
  var args: seq[DbVal]
  let w = where(query, args)
  int(db.scalarInt("SELECT COUNT(*) FROM papers" & w, args))

proc loadPage*(db: Db, query: PageQuery, limit, offset: int, withGist = false): seq[PaperItem] =
  ## The window [offset, offset + limit) of the filtered list: newest first (publication date, then id), or best
  ## first (score, then date, then id). `withGist` also fills `gistSummary` (cards show it; the dense grid does not).
  var args: seq[DbVal]
  let w = where(query, args)
  args.add dbv(limit)
  args.add dbv(offset)
  let order = if query.sort == soBest: " ORDER BY relevance_score DESC, published_at DESC, id DESC"
              else: " ORDER BY published_at DESC, id DESC"
  for row in db.query("SELECT " & ListColumns & (if withGist: ", gist" else: "") & " FROM papers" & w &
                    order & " LIMIT ? OFFSET ?", args):
    var paper = toList(row)
    if withGist and row[12].len > 0: paper.gistSummary = row[12].split('\n')
    result.add paper

proc loadDetail*(db: Db, id: int64): PaperItem =
  ## One paper with abstract and gist; `id` 0 in the result if it does not exist.
  let rows = db.query("SELECT " & ListColumns & ", abstract_raw, gist FROM papers WHERE id = ?", id)
  if rows.len == 0: return
  result = toList(rows[0])
  result.abstractRaw = rows[0][12]
  if rows[0][13].len > 0: result.gistSummary = rows[0][13].split('\n')
  for row in db.query("SELECT topic FROM watch WHERE paper_id = ? ORDER BY topic", id): result.topics.add row[0]

proc upsertPaper*(db: Db, key: string, paper: PaperItem, fetchedAt: int64): tuple[id: int64, isNew: bool] =
  ## Stores a paper under its identity `key` ("arxiv:<id>", "doi:<doi>", ...). A paper seen again (another feed, a
  ## new arXiv version) keeps its vault state; empty fields never overwrite known ones, categories are merged.
  let known = db.query("SELECT id, category FROM papers WHERE key = ?", key)
  let category = if known.len > 0: mergeTokens(known[0][1], paper.category) else: paper.category
  db.exec("""INSERT INTO papers (key, doi, arxiv_id, title, authors, category, published_at, fetched_at,
               abstract_raw, gist, pdf_url, relevance_score)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(key) DO UPDATE SET
               title = excluded.title,
               doi = CASE WHEN excluded.doi <> '' THEN excluded.doi ELSE doi END,
               arxiv_id = CASE WHEN excluded.arxiv_id <> '' THEN excluded.arxiv_id ELSE arxiv_id END,
               authors = CASE WHEN excluded.authors <> '' THEN excluded.authors ELSE authors END,
               category = excluded.category,
               abstract_raw = CASE WHEN excluded.abstract_raw <> '' THEN excluded.abstract_raw ELSE abstract_raw END,
               gist = CASE WHEN excluded.gist <> '' THEN excluded.gist ELSE gist END,
               pdf_url = CASE WHEN excluded.pdf_url <> '' THEN excluded.pdf_url ELSE pdf_url END,
               relevance_score = excluded.relevance_score""",
          key, paper.doi, paper.arxivId, paper.title, paper.authors.join(AuthorSep), category, paper.publishedAt, fetchedAt,
          paper.abstractRaw, paper.gistSummary.join("\n"), paper.pdfUrl, paper.relevanceScore)
  if known.len > 0: (parseBiggestInt(known[0][0]), false)
  else: (db.lastInsertId, true)

proc markDownloaded*(db: Db, id: int64, path: string) =
  db.exec("UPDATE papers SET is_pdf_downloaded = 1, local_pdf_path = ?, download_failures = 0 WHERE id = ?", path, id)

proc clearDownloaded*(db: Db, id: int64) =
  ## The file vanished from the vault (the user deleted or moved it): the paper counts as not downloaded again.
  db.exec("UPDATE papers SET is_pdf_downloaded = 0, local_pdf_path = '', download_failures = 0 WHERE id = ?", id)

proc markDownloadFailed*(db: Db, id: int64) =
  db.exec("UPDATE papers SET download_failures = download_failures + 1 WHERE id = ?", id)

proc pendingDownloads*(db: Db, threshold: float32, maxFailures, limit: int): seq[PaperItem] =
  ## Papers worth keeping (score >= threshold) whose PDF is not in the vault yet, best first. A paper that failed
  ## `maxFailures` times is left alone.
  for row in db.query("SELECT " & ListColumns & " FROM papers WHERE relevance_score >= ? AND is_pdf_downloaded = 0 " &
                    "AND pdf_url <> '' AND download_failures < ? ORDER BY relevance_score DESC, published_at DESC LIMIT ?",
                    threshold, maxFailures, limit):
    result.add toList(row)

proc rescore*(db: Db, cfg: ScoreConfig, nowUnix: int64): int =
  ## Recomputes every score (recency decays, the user may have changed weights); returns the number of papers.
  ## Works through the table in chunks, so the abstracts of a large archive are never all in memory at once.
  const Chunk = 1000
  var lastId = 0'i64
  db.execScript("BEGIN;")
  try:
    while true:
      let rows = db.query("SELECT id, title, authors, category, published_at, pdf_url, abstract_raw, relevance_score " &
                          "FROM papers WHERE id > ? ORDER BY id LIMIT ?", lastId, Chunk)
      if rows.len == 0: break
      for row in rows:
        let paper = PaperItem(title: row[1], authors: splitAuthors(row[2]), category: row[3], publishedAt: parseBiggestInt(row[4]),
                          pdfUrl: row[5], abstractRaw: row[6])
        let score = scorePaper(cfg, paper, nowUnix)
        lastId = parseBiggestInt(row[0])
        if abs(score - float32(parseFloat(row[7]))) > 0.001:
          db.exec("UPDATE papers SET relevance_score = ? WHERE id = ?", score, lastId)
        inc result
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc getMeta*(db: Db, key: string): string =
  let row = db.query("SELECT value FROM meta WHERE key = ?", key)
  if row.len > 0: row[0][0] else: ""

proc setMeta*(db: Db, key, value: string) =
  db.exec("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value)

proc categories*(db: Db): seq[string] =
  ## Primary categories in use, most papers first.
  for row in db.query("SELECT CASE WHEN instr(category, ' ') > 0 THEN substr(category, 1, instr(category, ' ') - 1) " &
                    "ELSE category END AS c, COUNT(*) FROM papers WHERE category <> '' GROUP BY c ORDER BY COUNT(*) DESC, c"):
    result.add row[0]

proc categoryCounts*(db: Db): seq[tuple[category: string, count: int]] =
  ## Like `categories`, with the number of papers per primary category.
  for row in db.query("SELECT CASE WHEN instr(category, ' ') > 0 THEN substr(category, 1, instr(category, ' ') - 1) " &
                    "ELSE category END AS c, COUNT(*) FROM papers WHERE category <> '' GROUP BY c ORDER BY COUNT(*) DESC, c"):
    result.add (row[0], int(parseBiggestInt(row[1])))

proc prune*(db: Db, keepDays: int, nowUnix: int64) =
  ## Papers older than `keepDays` whose PDF is not in the vault are dropped (the vault is the user's library).
  db.exec("DELETE FROM papers WHERE published_at < ? AND is_pdf_downloaded = 0", nowUnix - keepDays.int64 * 86400)
  db.exec("DELETE FROM watch WHERE paper_id NOT IN (SELECT id FROM papers)")

proc maxId*(db: Db): int64 = db.scalarInt("SELECT COALESCE(MAX(id), 0) FROM papers")

# ---- watched topics ------------------------------------------------------------------------------------------

proc listTopics*(db: Db): seq[Topic] =
  ## In the order they were created.
  for row in db.query("SELECT name, terms, category FROM topics ORDER BY rowid"):
    var topic = Topic(name: row[0], category: row[2])
    for term in row[1].split('\n'):
      if term.len > 0: topic.terms.add term
    result.add topic

proc addTopic*(db: Db, topic: Topic): bool =
  ## False if a topic of that name exists (names compare case-insensitively), the limit is reached or it has no terms.
  if topic.terms.len == 0 or topic.name.len == 0: return false
  if db.scalarInt("SELECT COUNT(*) FROM topics") >= MaxTopics: return false
  db.exec("INSERT OR IGNORE INTO topics (name, terms, category) VALUES (?, ?, ?)", topic.name, topic.terms.join("\n"), topic.category)
  db.changes() > 0

proc addTermToTopic*(db: Db, name, term: string): bool =
  ## False if the topic is unknown or already has that term (compared case-insensitively).
  let rows = db.query("SELECT terms FROM topics WHERE name = ?", name)
  if rows.len == 0 or term.len == 0: return false
  var terms = rows[0][0].split('\n')
  for topic in terms:
    if topic.toLowerAscii == term.toLowerAscii: return false
  terms.add term
  db.exec("UPDATE topics SET terms = ? WHERE name = ?", terms.join("\n"), name)
  true

proc removeTopic*(db: Db, name: string) =
  db.exec("DELETE FROM topics WHERE name = ?", name)
  db.exec("DELETE FROM watch WHERE topic = ?", name)

proc setWatch*(db: Db, paperId: int64, names: seq[string], seen: bool) =
  ## Records that the paper matches these topics. A match that is already recorded keeps its state.
  for n in names:
    db.exec("INSERT OR IGNORE INTO watch (paper_id, topic, seen) VALUES (?, ?, ?)", paperId, n, seen)

proc markWatchSeen*(db: Db, paperId: int64) =
  db.exec("UPDATE watch SET seen = 1 WHERE paper_id = ? AND seen = 0", paperId)

proc markAllWatchSeen*(db: Db, query: PageQuery) =
  ## Everything the current view lists counts as looked at.
  var args: seq[DbVal]
  let w = where(query, args)
  db.exec("UPDATE watch SET seen = 1 WHERE seen = 0 AND paper_id IN (SELECT id FROM papers" & w & ")", args)

proc watchNewTotal*(db: Db): int =
  ## Papers with at least one match nobody has looked at yet.
  int(db.scalarInt("SELECT COUNT(DISTINCT paper_id) FROM watch WHERE seen = 0"))

proc watchSummary*(db: Db): seq[tuple[topic: string, fresh, total: int]] =
  ## Per topic that has matches: unseen and all matches.
  for row in db.query("SELECT topic, SUM(CASE WHEN seen = 0 THEN 1 ELSE 0 END), COUNT(*) FROM watch " &
                    "GROUP BY topic ORDER BY topic"):
    result.add (row[0], parseInt(row[1]), parseInt(row[2]))

proc rematchTopic*(db: Db, topic: Topic): int =
  ## Matches the papers already stored against one topic (a new topic, a new term). These matches count as seen: they
  ## are not news, and a new topic must not light up hundreds of rows. Returns the number of matching papers.
  const Chunk = 1000
  var lastId = 0'i64
  db.execScript("BEGIN;")
  try:
    while true:
      let rows = db.query("SELECT id, title, abstract_raw, category FROM papers WHERE id > ? ORDER BY id LIMIT ?",
                          lastId, Chunk)
      if rows.len == 0: break
      for row in rows:
        lastId = parseBiggestInt(row[0])
        if matchTopics([topic], row[1], row[2], row[3]).len > 0:
          db.setWatch(lastId, @[topic.name], true)
          inc result
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc replaceTopic*(db: Db, topic: Topic): int =
  ## The topic of that name gets these terms and this category, and its matches are worked out again: papers that no
  ## longer match drop out, new matches count as seen (as in `rematchTopic`), unseen ones that still match stay
  ## unseen. Returns the number of matching papers, -1 if there is no such topic or `t` has no terms.
  let rows = db.query("SELECT name FROM topics WHERE name = ?", topic.name)
  if rows.len == 0 or topic.terms.len == 0: return -1
  var topic = topic
  topic.name = rows[0][0]                             # the stored spelling: the watch rows carry it
  var unseen: seq[int64]
  for row in db.query("SELECT paper_id FROM watch WHERE topic = ? AND seen = 0", topic.name):
    unseen.add parseBiggestInt(row[0])
  db.exec("UPDATE topics SET terms = ?, category = ? WHERE name = ?", topic.terms.join("\n"), topic.category, topic.name)
  db.exec("DELETE FROM watch WHERE topic = ?", topic.name)
  result = db.rematchTopic(topic)
  for id in unseen:
    db.exec("UPDATE watch SET seen = 0 WHERE paper_id = ? AND topic = ?", id, topic.name)
