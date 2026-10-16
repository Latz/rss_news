## The paper repository: PaperRadar's own SQLite database (WAL mode, `papers` with the columns of the spec, plus an
## FTS5 index over title, authors, DOI and arXiv id). The feed daemon's `feeds.db` is only the source; everything the
## grid shows comes from here, through limit/offset windows, so memory does not grow with the archive.
##
## List queries leave `abstractRaw` and `gistSummary` empty (the grid does not need them); `loadDetail` has them.
import std/strutils
import winsqlite, ../types, ../engine/scorer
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
                "relevance_score, is_pdf_downloaded"

type
  PageQuery* = object
    minScore*: float32
    text*: string              ## what the user typed after "/" (see `ftsQuery`)
    category*: string          ## "" = every category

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
    for c in w:
      if c in {'a'..'z', 'A'..'Z', '0'..'9'} or c.ord >= 128: hasAlnum = true
      else: plain = false
    if not hasAlnum: continue
    terms.add (if plain: "\"" & w & "\"*" else: "\"" & w & "\"")
  terms.join(" ")

func splitAuthors(s: string): seq[string] =
  if s.len == 0: return
  for a in s.split(AuthorSep):
    if a.len > 0: result.add a

func mergeTokens(a, b: string): string =
  ## Space-separated token lists, `a` first, no duplicates ("cs.SE" + "cs.PL cs.SE" -> "cs.SE cs.PL").
  var toks = a.splitWhitespace
  for t in b.splitWhitespace:
    if t notin toks: toks.add t
  toks.join(" ")

proc toList(r: Row): PaperItem =
  PaperItem(id: parseBiggestInt(r[0]), doi: r[1], arxivId: r[2], title: r[3], authors: splitAuthors(r[4]),
            category: r[5], publishedAt: parseBiggestInt(r[6]), pdfUrl: r[7], localPdfPath: r[8],
            relevanceScore: float32(parseFloat(r[9])), isPdfDownloaded: r[10] == "1")

proc where(q: PageQuery, args: var seq[DbVal]): string =
  result = " WHERE relevance_score >= ?"
  args.add dbv(q.minScore)
  let fts = ftsQuery(q.text)
  if fts.len > 0:
    result.add " AND id IN (SELECT rowid FROM papers_fts WHERE papers_fts MATCH ?)"
    args.add dbv(fts)
  if q.category.len > 0:
    result.add " AND instr(' ' || category || ' ', ' ' || ? || ' ') > 0"
    args.add dbv(q.category)

proc countPapers*(db: Db, q: PageQuery): int =
  var args: seq[DbVal]
  let w = where(q, args)
  int(db.scalarInt("SELECT COUNT(*) FROM papers" & w, args))

proc loadPage*(db: Db, q: PageQuery, limit, offset: int): seq[PaperItem] =
  ## Newest first (publication date, then id), the window [offset, offset + limit) of the filtered list.
  var args: seq[DbVal]
  let w = where(q, args)
  args.add dbv(limit)
  args.add dbv(offset)
  for r in db.query("SELECT " & ListColumns & " FROM papers" & w &
                    " ORDER BY published_at DESC, id DESC LIMIT ? OFFSET ?", args):
    result.add toList(r)

proc loadDetail*(db: Db, id: int64): PaperItem =
  ## One paper with abstract and gist; `id` 0 in the result if it does not exist.
  let rows = db.query("SELECT " & ListColumns & ", abstract_raw, gist FROM papers WHERE id = ?", id)
  if rows.len == 0: return
  result = toList(rows[0])
  result.abstractRaw = rows[0][11]
  if rows[0][12].len > 0: result.gistSummary = rows[0][12].split('\n')

proc upsertPaper*(db: Db, key: string, p: PaperItem, fetchedAt: int64): tuple[id: int64, isNew: bool] =
  ## Stores a paper under its identity `key` ("arxiv:<id>", "doi:<doi>", ...). A paper seen again (another feed, a
  ## new arXiv version) keeps its vault state; empty fields never overwrite known ones, categories are merged.
  let known = db.query("SELECT id, category FROM papers WHERE key = ?", key)
  let category = if known.len > 0: mergeTokens(known[0][1], p.category) else: p.category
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
          key, p.doi, p.arxivId, p.title, p.authors.join(AuthorSep), category, p.publishedAt, fetchedAt,
          p.abstractRaw, p.gistSummary.join("\n"), p.pdfUrl, p.relevanceScore)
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
  for r in db.query("SELECT " & ListColumns & " FROM papers WHERE relevance_score >= ? AND is_pdf_downloaded = 0 " &
                    "AND pdf_url <> '' AND download_failures < ? ORDER BY relevance_score DESC, published_at DESC LIMIT ?",
                    threshold, maxFailures, limit):
    result.add toList(r)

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
      for r in rows:
        let p = PaperItem(title: r[1], authors: splitAuthors(r[2]), category: r[3], publishedAt: parseBiggestInt(r[4]),
                          pdfUrl: r[5], abstractRaw: r[6])
        let s = scorePaper(cfg, p, nowUnix)
        lastId = parseBiggestInt(r[0])
        if abs(s - float32(parseFloat(r[7]))) > 0.001:
          db.exec("UPDATE papers SET relevance_score = ? WHERE id = ?", s, lastId)
        inc result
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc getMeta*(db: Db, key: string): string =
  let r = db.query("SELECT value FROM meta WHERE key = ?", key)
  if r.len > 0: r[0][0] else: ""

proc setMeta*(db: Db, key, value: string) =
  db.exec("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value)

proc categories*(db: Db): seq[string] =
  ## Primary categories in use, most papers first.
  for r in db.query("SELECT CASE WHEN instr(category, ' ') > 0 THEN substr(category, 1, instr(category, ' ') - 1) " &
                    "ELSE category END AS c, COUNT(*) FROM papers WHERE category <> '' GROUP BY c ORDER BY COUNT(*) DESC, c"):
    result.add r[0]

proc prune*(db: Db, keepDays: int, nowUnix: int64) =
  ## Papers older than `keepDays` whose PDF is not in the vault are dropped (the vault is the user's library).
  db.exec("DELETE FROM papers WHERE published_at < ? AND is_pdf_downloaded = 0", nowUnix - keepDays.int64 * 86400)

proc maxId*(db: Db): int64 = db.scalarInt("SELECT COALESCE(MAX(id), 0) FROM papers")
