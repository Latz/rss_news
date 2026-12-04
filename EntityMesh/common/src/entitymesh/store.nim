## SQLite persistence of the knowledge graph, in the database FeedDaemon / EchoChamber fill (matrix.db).
## EntityMesh adds its own tables next to the `articles` table it reads (the schema of the spec, plus `em_processed`,
## which remembers which articles have been analysed). Owned by the worker thread; the UI never touches it.
import std/[os, tables, json, algorithm, times, strutils, unicode, sets]
import ./[model, extract, byline]
import sqlite                           # common/sqlite

const Schema = """
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;

-- the table the daemon / EchoChamber deliver into (same definition, so that an empty database works, too)
CREATE TABLE IF NOT EXISTS articles (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    teaser TEXT,
    image_url TEXT,
    content_clean TEXT,
    url TEXT UNIQUE NOT NULL,
    publisher_domain TEXT NOT NULL,
    published_at INTEGER NOT NULL,
    category TEXT,
    pos_x REAL NOT NULL,
    pos_y REAL NOT NULL,
    read_status INTEGER DEFAULT 0,
    bookmarked INTEGER DEFAULT 0,
    created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_articles_published ON articles(published_at);

CREATE TABLE IF NOT EXISTS entities (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    canonical_name TEXT NOT NULL UNIQUE,
    entity_type TEXT NOT NULL,
    aliases_json TEXT,
    first_seen INTEGER NOT NULL,
    last_seen INTEGER NOT NULL,
    mention_count INTEGER DEFAULT 1
);
CREATE TABLE IF NOT EXISTS entity_edges (
    source_id INTEGER REFERENCES entities(id) ON DELETE CASCADE,
    target_id INTEGER REFERENCES entities(id) ON DELETE CASCADE,
    relation_type TEXT NOT NULL,
    weight REAL DEFAULT 1.0,
    last_updated INTEGER NOT NULL,
    article_id TEXT REFERENCES articles(id) ON DELETE CASCADE,
    PRIMARY KEY (source_id, target_id, relation_type, article_id)
);
CREATE INDEX IF NOT EXISTS idx_entities_type ON entities(entity_type);
CREATE INDEX IF NOT EXISTS idx_edges_nodes ON entity_edges(source_id, target_id);
CREATE INDEX IF NOT EXISTS idx_edges_updated ON entity_edges(last_updated);
CREATE INDEX IF NOT EXISTS idx_edges_target ON entity_edges(target_id);
CREATE INDEX IF NOT EXISTS idx_edges_article ON entity_edges(article_id);

CREATE TABLE IF NOT EXISTS em_processed (article_id TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS em_authored (article_id TEXT PRIMARY KEY);   -- the byline of these articles is linked

-- the watch list: starred entities (since_row: rows up to it were there before the star) and how far the user has looked
CREATE TABLE IF NOT EXISTS em_watch (
    entity_id INTEGER PRIMARY KEY REFERENCES entities(id) ON DELETE CASCADE,
    since_row INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS em_watch_seen (id INTEGER PRIMARY KEY CHECK (id = 1), row INTEGER NOT NULL);

-- duplicates the user merged: a name found later goes straight to the entity it was merged into; and pairs the user
-- said are not the same (no merge hint for them again)
CREATE TABLE IF NOT EXISTS em_merged (
    name TEXT PRIMARY KEY,
    into_id INTEGER NOT NULL REFERENCES entities(id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS em_merge_no (lo INTEGER NOT NULL, hi INTEGER NOT NULL, PRIMARY KEY (lo, hi));

-- entities the user said are none (left out of every snapshot until shown again)
CREATE TABLE IF NOT EXISTS em_blocked (entity_id INTEGER PRIMARY KEY REFERENCES entities(id) ON DELETE CASCADE);
-- entities whose type the user set (a new analysis keeps it; every other type is decided again)
CREATE TABLE IF NOT EXISTS em_user_type (entity_id INTEGER PRIMARY KEY REFERENCES entities(id) ON DELETE CASCADE);
-- "analysis": the version of the extraction the relation rows come from (AnalysisVersion); "rebase_watch": 1 while a
-- new analysis runs (the watch list must not take its rows for news)
CREATE TABLE IF NOT EXISTS em_meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL);

-- the AI's judgement of entities and of pairs (cache: a verdict is asked for once and then reused)
CREATE TABLE IF NOT EXISTS em_ai (
    entity_id INTEGER PRIMARY KEY REFERENCES entities(id) ON DELETE CASCADE,
    valid INTEGER NOT NULL,
    kind TEXT NOT NULL,
    importance REAL NOT NULL,
    rated_at INTEGER NOT NULL
);
-- names the AI (or the user) found to be no entity: the extraction leaves them out, so they do not come back after a new
-- analysis
CREATE TABLE IF NOT EXISTS em_ai_reject (
    name TEXT PRIMARY KEY,
    reason TEXT NOT NULL,
    rated_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS em_ai_usage (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    requests INTEGER NOT NULL,
    in_tokens INTEGER NOT NULL,
    out_tokens INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS em_ai_rel (
    lo INTEGER NOT NULL,
    hi INTEGER NOT NULL,
    relation_type TEXT NOT NULL,
    dir INTEGER NOT NULL,
    rated_at INTEGER NOT NULL,
    PRIMARY KEY (lo, hi)
);
"""

const
  AnalysisVersion* = 5          ## raised when the extraction changes: the relations are then built again (2: tickers, "New York ...", 3: contractions, 4: function words, 5: name particles)
  AiPromptVersion = 2            ## raised when the entity prompt changes: the verdicts "invalid" of the old one are asked again
  ProcessWindowDays* = 45       ## older articles are not analysed
  KeepArticleDays* = 60          ## articles (and with them their relations) older than this are deleted
  KeepEntityDays = 120           ## entities without any edge and not seen for this long are removed
  MaxAliases = 8

type
  EntRec = object
    id: int64
    kind: EntityType
    aliases: seq[string]
    aliasesDirty: bool

  PairAcc = object
    lo, hi: int64                    ## the entity ids (lo < hi)
    a, b: int32                      ## their slots in the cache
    w: float32
    first: int64                     ## timestamp of the oldest row of the pair
    kindW: array[RelKind, float32]
    fwd: array[RelKind, float32]     ## weight of the rows that run from the smaller to the larger id

  RecentRow = object
    ts: int64
    a, b: int32                      ## slots of source and target
    w: float32                       ## raw weight

  EdgeCache* = ref object
    ## The relation rows are only ever appended (INSERT OR IGNORE), so their sum per entity pair can be kept between
    ## snapshots: weights are decayed to `at`, and a new snapshot only reads the rows added since `lastRow`.
    pairIdx: Table[int64, int32]     ## (lo shl 32) or hi -> index into `pairs`
    pairs: seq[PairAcc]              ## in the order the pairs first appeared (deterministic: rows come in rowid order)
    slotOf: Table[int64, int32]      ## entity id -> dense slot, so that the per-snapshot work indexes arrays, not tables
    recent: seq[RecentRow]           ## the rows of the last RiseDays (heat and rise); older ones are dropped on every snapshot
    at: int64                        ## the time the weights in `pairs` are decayed to
    lastRow: int64                   ## highest rowid of entity_edges that is included
    fullAt*: int64                    ## when `pairs` was last built from scratch
    minRow: int64                    ## lowest rowid of entity_edges at the last full scan (a higher one = old rows were deleted)
    names: Table[int64, string]      ## entity names (canonical_name never changes)

  Store* = object
    db: PDb
    edges*: EdgeCache
    ents: Table[string, EntRec]
    surnames: Table[string, string]     ## lower-case surname -> the one known person with it ("" when ambiguous)
    merged: Table[string, string]       ## canonical name merged away -> the canonical name it lives on in (em_merged)
    rejected: HashSet[string]           ## names that are no entity (em_ai_reject): analyze skips them
    rebaseDue: bool                     ## a new analysis runs: when it is done the watch list starts from its end
    retype: HashSet[string]             ## during a new analysis: entities whose type the next direct mention decides
    doneAtRow: int64                    ## MAX(rowid) of articles when everything was found analysed (0: unknown)

proc loadAliases(raw: string): seq[string] =
  if raw.len == 0: return
  try:
    for n in parseJson(raw): result.add n.getStr
  except CatchableError: discard

proc registerPerson(s: var Store, name: string) =
  let sp = name.rfind(' ')
  if sp < 0: return
  let key = unicode.toLower(name[sp + 1 .. ^1])
  if key in s.surnames and s.surnames[key] != name: s.surnames[key] = ""
  else: s.surnames[key] = name

proc openStore*(path: string): Store =
  if path != ":memory:": createDir(path.parentDir)
  result.db = openDb(path)
  result.edges = EdgeCache()
  result.db.exec(Schema)
  try: result.db.exec("ALTER TABLE articles ADD COLUMN image_url TEXT")   # a database made before the lead images
  except CatchableError: discard                                           # ... or one that has the column already
  try: result.db.exec("ALTER TABLE articles ADD COLUMN author TEXT")      # the same for the bylines
  except CatchableError: discard
  let now = getTime().toUnix
  # housekeeping: forget analysis marks of pruned articles and entities nothing refers to any more
  let old = result.db.prepare("DELETE FROM articles WHERE published_at < ?1")
  old.bindInt(1, now - KeepArticleDays * 86400)
  discard old.step()
  finalize(old)
  result.db.exec("DELETE FROM em_processed WHERE article_id NOT IN (SELECT id FROM articles)")
  result.db.exec("DELETE FROM em_authored WHERE article_id NOT IN (SELECT id FROM articles)")
  let st = result.db.prepare("DELETE FROM entities WHERE last_seen < ?1 AND id NOT IN " &
    "(SELECT source_id FROM entity_edges UNION SELECT target_id FROM entity_edges)")
  st.bindInt(1, now - KeepEntityDays * 86400)
  discard st.step()
  finalize(st)
  let q = result.db.prepare("SELECT id, canonical_name, entity_type, COALESCE(aliases_json,''), mention_count FROM entities")
  while q.step():
    result.ents[q.colText(1)] = EntRec(id: q.colInt(0), kind: parseType(q.colText(2)), aliases: loadAliases(q.colText(3)))
    # a person nobody mentions (left over from an older analysis, e.g. "York Knicks") must not take lone surnames
    if result.ents[q.colText(1)].kind == etPerson and q.colInt(4) > 0: result.registerPerson(q.colText(1))
  finalize(q)
  let mq = result.db.prepare("SELECT m.name, e.canonical_name FROM em_merged m JOIN entities e ON e.id = m.into_id")
  while mq.step(): result.merged[mq.colText(0)] = mq.colText(1)
  finalize(mq)
  proc meta(db: PDb, key: string): int64 =
    let stm = db.prepare("SELECT value FROM em_meta WHERE key = ?1")
    stm.bindText(1, key)
    if stm.step(): result = stm.colInt(0)
    finalize(stm)
  if meta(result.db, "ai_prompt") < AiPromptVersion:
    # the verdicts "invalid" of an older prompt were often wrong (real places and clubs): ask again
    result.db.exec("DELETE FROM em_ai WHERE valid = 0")
    result.db.exec("INSERT OR REPLACE INTO em_meta (key, value) VALUES ('ai_prompt', " & $AiPromptVersion & ")")
  let rq = result.db.prepare("SELECT name FROM em_ai_reject")
  while rq.step(): result.rejected.incl rq.colText(0)
  finalize(rq)
  # relations from an older extraction are built again from the articles; entities (and what hangs on them: merges,
  # stars, hidden ones, corrected types) stay, their mention counts are counted anew
  let analysed = block:
    let stm = result.db.prepare("SELECT EXISTS (SELECT 1 FROM em_processed)")
    let any = stm.step() and stm.colInt(0) != 0
    finalize(stm)
    any
  if meta(result.db, "analysis") < AnalysisVersion and not analysed:        # a new database: nothing to redo
    result.db.exec("INSERT OR REPLACE INTO em_meta (key, value) VALUES ('analysis', " & $AnalysisVersion & ")")
  elif meta(result.db, "analysis") < AnalysisVersion:
    result.db.exec("PRAGMA foreign_keys = OFF")                 # lets SQLite empty the tables in one step
    result.db.exec("BEGIN")
    for ix in ["idx_edges_nodes", "idx_edges_updated", "idx_edges_target", "idx_edges_article"]:
      result.db.exec("DROP INDEX IF EXISTS " & ix)              # first: deleting without them is much cheaper
    result.db.exec("DELETE FROM entity_edges")
    result.db.exec("DELETE FROM em_processed")
    result.db.exec("DELETE FROM em_authored")
    result.db.exec("UPDATE entities SET mention_count = 0")
    result.surnames.clear()                                    # filled again by the persons the new analysis finds
    result.db.exec("INSERT OR REPLACE INTO em_meta (key, value) VALUES ('analysis', " & $AnalysisVersion & ")")
    result.db.exec("INSERT OR REPLACE INTO em_meta (key, value) VALUES ('rebase_watch', 1)")
    result.db.exec("COMMIT")
    result.db.exec("PRAGMA foreign_keys = ON")
  result.rebaseDue = meta(result.db, "rebase_watch") != 0
  if result.rebaseDue:
    # the types come from the extraction again (unless the user set them): an entity not counted yet in this analysis
    # takes the type of its next mention
    let rt = result.db.prepare("SELECT canonical_name FROM entities WHERE mention_count = 0 AND " &
      "id NOT IN (SELECT entity_id FROM em_user_type)")
    while rt.step(): result.retype.incl rt.colText(0)
    finalize(rt)
    # every batch would touch most pages of these indexes (rows in random order): without them a new analysis takes
    # a fraction of the time; rebaseWatchIfDone builds them again in one go
    for ix in ["idx_edges_nodes", "idx_edges_updated", "idx_edges_target", "idx_edges_article"]:
      result.db.exec("DROP INDEX IF EXISTS " & ix)

proc close*(s: var Store) = close(s.db)

# ---- articles: where they come from -------------------------------------------------------------------------------
type NewArticle* = object
  id*, title*, teaser*, content*, url*, domain*, imageUrl*: string
  author*: string               ## the feed's byline ("" = none)
  publishedAt*: int64

proc articleId*(url: string): string =
  ## The id EchoChamber uses (64-bit FNV-1a of the url, 16 hex digits): the same article from both sources is one row.
  var h = 0xcbf29ce484222325'u64
  for c in url: h = (h xor uint64(ord(c))) * 0x100000001b3'u64
  toHex(h, 16).toLowerAscii

proc addArticles*(s: Store, list: seq[NewArticle], now: int64): int =
  ## Inserts the articles that are not known yet (the url is unique). Returns how many were new.
  if list.len == 0: return
  let st = s.db.prepare("INSERT OR IGNORE INTO articles (id, title, teaser, content_clean, url, publisher_domain, " &
    "published_at, pos_x, pos_y, created_at, image_url, author) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 0, 0, ?8, ?9, ?10)")
  let upd = s.db.prepare("UPDATE articles SET " &
    "image_url = CASE WHEN COALESCE(image_url, '') = '' THEN ?1 ELSE image_url END, " &
    "author = CASE WHEN COALESCE(author, '') = '' THEN ?3 ELSE author END WHERE url = ?2")
  s.db.exec("BEGIN")
  try:
    for a in list:
      if a.url.len == 0 or a.title.len == 0: continue
      reset(st)
      st.bindText(1, if a.id.len > 0: a.id else: articleId(a.url))
      st.bindText(2, a.title); st.bindText(3, a.teaser); st.bindText(4, a.content); st.bindText(5, a.url)
      st.bindText(6, a.domain); st.bindInt(7, min(a.publishedAt, now)); st.bindInt(8, now); st.bindText(9, a.imageUrl)
      st.bindText(10, a.author)
      discard st.step()
      let added = s.db.changes()
      result += added
      if added == 0 and (a.imageUrl.len > 0 or a.author.len > 0):   # a known article: its image or byline may be missing
        reset(upd)
        upd.bindText(1, a.imageUrl); upd.bindText(2, a.url); upd.bindText(3, a.author)
        discard upd.step()
    s.db.exec("COMMIT")
  except CatchableError:
    s.db.exec("ROLLBACK")
    raise
  finally:
    finalize(st)
    finalize(upd)

proc importFrom*(s: Store, otherDb: string, now: int64): int =
  ## Copies the recent articles of another database with EchoChamber's `articles` table (read only there).
  if otherDb.len == 0 or not fileExists(otherDb): return
  let att = s.db.prepare("ATTACH DATABASE ?1 AS other")
  att.bindText(1, otherDb)
  try:
    discard att.step()
  finally:
    finalize(att)
  try:
    let st = s.db.prepare("INSERT OR IGNORE INTO articles (id, title, teaser, content_clean, url, publisher_domain, " &
      "published_at, pos_x, pos_y, created_at) SELECT id, title, teaser, content_clean, url, publisher_domain, " &
      "MIN(published_at, ?2), 0, 0, ?2 FROM other.articles WHERE published_at >= ?1")
    st.bindInt(1, now - ProcessWindowDays * 86400)
    st.bindInt(2, now)
    try:
      discard st.step()
      result = s.db.changes()
    finally:
      finalize(st)
  except SqliteError:
    discard                                   # no such table (yet): nothing to import
  finally:
    s.db.exec("DETACH DATABASE other")

proc knownUrls*(s: Store, limit = 20_000): seq[string] =
  ## For feedcore's "has this feed new items" logic.
  let st = s.db.prepare("SELECT url FROM articles ORDER BY published_at DESC LIMIT ?1")
  st.bindInt(1, limit)
  while st.step(): result.add st.colText(0)
  finalize(st)

# ---- analysis ---------------------------------------------------------------------------------------------------

type Article = object
  id, title, text: string
  publishedAt: int64

proc nextArticles(s: Store, since: int64, limit: int): seq[Article] =
  let st = s.db.prepare("SELECT a.id, a.title, COALESCE(a.teaser,'') || char(10) || COALESCE(a.content_clean,''), " &
    "a.published_at FROM articles a LEFT JOIN em_processed p ON p.article_id = a.id " &
    "WHERE p.article_id IS NULL AND a.published_at >= ?1 ORDER BY a.published_at LIMIT ?2")
  st.bindInt(1, since)
  st.bindInt(2, limit)
  while st.step():
    result.add Article(id: st.colText(0), title: st.colText(1), text: st.colText(2), publishedAt: st.colInt(3))
  finalize(st)

proc hasUnprocessed*(s: var Store, now: int64): bool =
  ## The scan over the window costs ~50 ms; while no article was added since it found nothing, the answer stays no
  ## (an analysed article stays analysed and the window only moves on).
  let top = s.db.prepare("SELECT COALESCE(MAX(rowid), 0) FROM articles")
  let maxRow = if top.step(): top.colInt(0) else: 0'i64
  finalize(top)
  if s.doneAtRow != 0 and maxRow == s.doneAtRow: return false
  let st = s.db.prepare("SELECT 1 FROM articles a LEFT JOIN em_processed p ON p.article_id = a.id " &
    "WHERE p.article_id IS NULL AND a.published_at >= ?1 LIMIT 1")
  st.bindInt(1, now - ProcessWindowDays * 86400)
  result = st.step()
  finalize(st)
  s.doneAtRow = if result: 0'i64 else: maxRow

proc entityId(s: var Store, m: Mention, ts: int64, ins, upd, alias: PStmt, direct = true): int64 =
  ## Finds or creates the entity; counts one mention and widens first/last seen. direct: the name was found as such
  ## (not a merged-away name or a lone surname): during a new analysis it may decide the entity's type (retype).
  var rec = s.ents.getOrDefault(m.name)
  if m.name in s.ents:
    if direct and m.name in s.retype:
      s.retype.excl m.name
      if rec.kind != m.kind:
        let st = s.db.prepare("UPDATE entities SET entity_type = ?2 WHERE id = ?1")
        st.bindInt(1, rec.id); st.bindText(2, typeNames[m.kind])
        discard st.step()
        finalize(st)
        rec.kind = m.kind
    reset(upd)
    upd.bindInt(1, ts); upd.bindInt(2, ts); upd.bindInt(3, rec.id)
    discard upd.step()
  else:
    reset(ins)
    ins.bindText(1, m.name); ins.bindText(2, typeNames[m.kind]); ins.bindText(3, "[]")
    ins.bindInt(4, ts); ins.bindInt(5, ts)
    discard ins.step()
    rec = EntRec(id: s.db.lastRowId, kind: m.kind)
  if m.alias.len > 0 and m.alias != m.name and m.alias notin rec.aliases and rec.aliases.len < MaxAliases:
    rec.aliases.add m.alias
    reset(alias)
    alias.bindText(1, $(%rec.aliases)); alias.bindInt(2, rec.id)
    discard alias.step()
  s.ents[m.name] = rec
  if rec.kind == etPerson: s.registerPerson(m.name)
  rec.id

proc analyze*(s: var Store, now: int64, batch = 400, maxBatches = 1000000): int =
  ## Extracts entities and relations from every article not analysed yet. Returns how many articles were done.
  let ins = s.db.prepare("INSERT INTO entities (canonical_name, entity_type, aliases_json, first_seen, last_seen, " &
    "mention_count) VALUES (?1, ?2, ?3, ?4, ?5, 1)")
  let upd = s.db.prepare("UPDATE entities SET first_seen = MIN(first_seen, ?1), last_seen = MAX(last_seen, ?2), " &
    "mention_count = mention_count + 1 WHERE id = ?3")
  let alias = s.db.prepare("UPDATE entities SET aliases_json = ?1 WHERE id = ?2")
  let edge = s.db.prepare("INSERT OR IGNORE INTO entity_edges (source_id, target_id, relation_type, weight, " &
    "last_updated, article_id) VALUES (?1, ?2, ?3, ?4, ?5, ?6)")
  let mark = s.db.prepare("INSERT OR IGNORE INTO em_processed (article_id) VALUES (?1)")
  defer:
    for st in [ins, upd, alias, edge, mark]: finalize(st)
  for _ in 0 ..< maxBatches:
    let arts = s.nextArticles(now - ProcessWindowDays * 86400, batch)
    if arts.len == 0: break
    s.db.exec("BEGIN")
    try:
      for a in arts:
        let ex = extract(a.title, a.text)
        let damp = tickerFactor(a.title, ex.mentions.len)   # a ticker / live blog / digest links everything weakly
        var ids = initTable[string, int64]()          # name as extracted -> entity id
        var counted = initHashSet[int64]()
        for m0 in ex.mentions:
          if m0.name in s.rejected and m0.name notin s.merged: continue   # the AI said: no entity
          var m = m0
          var direct = true                                 # found as such: may decide the type in a new analysis
          let into = s.merged.getOrDefault(m.name)           # a name the user merged into another entity
          if into.len > 0:
            direct = false
            m.alias = m.name
            m.name = into
          # a lone surname is the full name of the one person with that surname seen before ("Trump")
          if ' ' notin m.name and (m.kind == etPerson or m.guess):
            let full = s.surnames.getOrDefault(unicode.toLower(m.name))
            if full.len > 0 and full != m.name:
              m.alias = m.name
              m.name = full
              m.kind = etPerson
              direct = false
          if m.name in s.ents and s.ents[m.name].id in counted:
            ids[m0.name] = s.ents[m.name].id               # the same entity twice in one article counts once
          else:
            ids[m0.name] = s.entityId(m, min(a.publishedAt, now), ins, upd, alias, direct)
            counted.incl ids[m0.name]
        for r in ex.relations:
          if r.a notin ids or r.b notin ids or ids[r.a] == ids[r.b]: continue
          reset(edge)
          edge.bindInt(1, ids[r.a]); edge.bindInt(2, ids[r.b]); edge.bindText(3, relNames[r.kind])
          edge.bindFloat(4, r.weight * damp); edge.bindInt(5, min(a.publishedAt, now)); edge.bindText(6, a.id)
          discard edge.step()
        reset(mark)
        mark.bindText(1, a.id)
        discard mark.step()
        inc result
      s.db.exec("COMMIT")
    except CatchableError:
      s.db.exec("ROLLBACK")
      raise

proc analyzeAuthors*(s: var Store, now: int64, batch = 500): int =
  ## Links the people of each analysed article's byline to what the article is about: its (at most 5) entities with
  ## the most relation weight in it. Kept apart from `analyze`, so a byline that arrives later is linked, too.
  ## Returns how many articles were done.
  let arts = s.db.prepare("SELECT a.id, a.author, a.published_at FROM articles a JOIN em_processed p ON p.article_id = a.id " &
    "LEFT JOIN em_authored d ON d.article_id = a.id WHERE d.article_id IS NULL AND COALESCE(a.author, '') <> '' LIMIT ?1")
  let main = s.db.prepare("SELECT x, SUM(w) AS sw FROM (SELECT source_id AS x, weight AS w FROM entity_edges " &
    "WHERE article_id = ?1 AND relation_type <> 'WRITES_ABOUT' UNION ALL SELECT target_id, weight FROM entity_edges " &
    "WHERE article_id = ?1 AND relation_type <> 'WRITES_ABOUT') GROUP BY x ORDER BY sw DESC, x LIMIT 5")
  let ins = s.db.prepare("INSERT INTO entities (canonical_name, entity_type, aliases_json, first_seen, last_seen, " &
    "mention_count) VALUES (?1, ?2, ?3, ?4, ?5, 1)")
  let upd = s.db.prepare("UPDATE entities SET first_seen = MIN(first_seen, ?1), last_seen = MAX(last_seen, ?2), " &
    "mention_count = mention_count + 1 WHERE id = ?3")
  let alias = s.db.prepare("UPDATE entities SET aliases_json = ?1 WHERE id = ?2")
  let edge = s.db.prepare("INSERT OR IGNORE INTO entity_edges (source_id, target_id, relation_type, weight, " &
    "last_updated, article_id) VALUES (?1, ?2, 'WRITES_ABOUT', 0.3, ?3, ?4)")
  let mark = s.db.prepare("INSERT OR IGNORE INTO em_authored (article_id) VALUES (?1)")
  defer:
    for st in [arts, main, ins, upd, alias, edge, mark]: finalize(st)
  arts.bindInt(1, batch)
  var todo: seq[(string, string, int64)]
  while arts.step(): todo.add (arts.colText(0), arts.colText(1), arts.colInt(2))
  if todo.len == 0: return
  s.db.exec("BEGIN")
  try:
    for (id, author, ts0) in todo:
      let ts = min(ts0, now)
      let people = splitByline(author)
      var about: seq[int64]
      if people.len > 0:
        reset(main)
        main.bindText(1, id)
        while main.step(): about.add main.colInt(0)
      for p in people:
        let same = s.ents.getOrDefault(p).id                # the journalist named in the own article is no topic
        let aid = s.entityId(Mention(name: AuthorPrefix & p, kind: etAuthor), ts, ins, upd, alias)
        for x in about:
          if x == same or x == aid: continue
          reset(edge)
          edge.bindInt(1, aid); edge.bindInt(2, x); edge.bindInt(3, ts); edge.bindText(4, id)
          discard edge.step()
      reset(mark)
      mark.bindText(1, id)
      discard mark.step()
      inc result
    s.db.exec("COMMIT")
  except CatchableError:
    s.db.exec("ROLLBACK")
    raise

proc backfillAuthors*(s: Store, feedsDb: string): int =
  ## Bylines of articles that came in before EntityMesh kept them, from the daemon's feeds.db (read only there; one
  ## without an author column is skipped). Returns how many articles got one.
  if feedsDb.len == 0 or not fileExists(feedsDb): return
  let att = s.db.prepare("ATTACH DATABASE ?1 AS fd")
  att.bindText(1, feedsDb)
  try:
    discard att.step()
  finally:
    finalize(att)
  try:
    s.db.exec("UPDATE articles SET author = (SELECT f.author FROM fd.articles f WHERE f.url = articles.url AND " &
      "COALESCE(f.author, '') <> '' LIMIT 1) WHERE COALESCE(author, '') = '' AND url IN " &
      "(SELECT url FROM fd.articles WHERE COALESCE(author, '') <> '')")
    result = s.db.changes()
  except SqliteError:
    discard                                   # no such table / column (an older daemon)
  finally:
    s.db.exec("DETACH DATABASE fd")

proc blocked*(s: Store): tuple[ids: seq[int64], names: seq[string]] =
  let st = s.db.prepare("SELECT b.entity_id, e.canonical_name FROM em_blocked b JOIN entities e ON e.id = b.entity_id " &
    "ORDER BY e.canonical_name")
  while st.step():
    result.ids.add st.colInt(0)
    result.names.add displayName(st.colText(1))
  finalize(st)

# ---- snapshot for the UI ----------------------------------------------------------------------------------------

const
  FullRescanSec = 1800             ## the cache is rebuilt from scratch this often (rows deleted behind our back, drift)
  RiseDays = 16                    ## the rise compares the last 48 h with the 14 days before them
  RiseMinHeat = 2'f32              ## below this 48 h weight an entity does not count as rising (one mention is no trend)
  RiseSmooth = 3'f32               ## added to both sides: an entity out of nowhere must be loud to rank high

proc count(s: Store, sql: string): int =
  let st = s.db.prepare(sql)
  if st.step(): result = int(st.colInt(0))
  finalize(st)

proc riseOf*(heat, base: float32): float32 =
  ## How much more an entity is mentioned in the last 48 h than in an average 48 h of the 14 days before (0 = too
  ## little to tell). RiseSmooth keeps an entity that was never seen before from rising without bound.
  if heat < RiseMinHeat: 0'f32 else: (heat + RiseSmooth) / (base / float32((RiseDays - 2) div 2) + RiseSmooth)

proc rowidEnd(s: Store, fn: string): int64 =
  ## MIN / MAX of the rowid are answered from the b-tree's ends (a COUNT(*) would walk all rows: 100+ ms at a million)
  let st = s.db.prepare("SELECT COALESCE(" & fn & "(rowid), 0) FROM entity_edges")
  if st.step(): result = st.colInt(0)
  finalize(st)

proc slotFor(cache: EdgeCache, id: int64): int32 =
  result = cache.slotOf.getOrDefault(id, -1)
  if result < 0:
    result = int32(cache.slotOf.len)
    cache.slotOf[id] = result

proc updateEdgeCache(s: Store, now: int64): int64 =
  ## Brings the cached pair table up to `now`: a full rescan when it is stale, else decay plus the new rows.
  ## Returns the highest edge rowid.
  let cache = s.edges
  let maxRow = rowidEnd(s, "MAX")
  let minRow = rowidEnd(s, "MIN")
  if cache.fullAt == 0 or now - cache.fullAt >= FullRescanSec or maxRow < cache.lastRow or minRow != cache.minRow:
    cache.minRow = minRow
    cache.pairIdx.clear()
    cache.pairs.setLen(0)
    cache.recent.setLen(0)
    cache.lastRow = 0
    cache.fullAt = now
  elif now != cache.at:                          # decay what is there to `now`; the new rows come in at `now`, too
    let f = decay(float64(now - cache.at))
    for acc in cache.pairs.mitems:
      acc.w *= f
      for k in RelKind:
        acc.kindW[k] *= f
        acc.fwd[k] *= f
  cache.at = now
  let recentFrom = now - RiseDays * 86400
  if maxRow > cache.lastRow:
    let st = s.db.prepare("SELECT source_id, target_id, relation_type, weight, last_updated FROM entity_edges " &
      "WHERE rowid > ?1 AND rowid <= ?2 AND last_updated >= ?3 ORDER BY rowid")
    st.bindInt(1, cache.lastRow)
    st.bindInt(2, maxRow)
    st.bindInt(3, now - HorizonDays * 86400)
    while st.step():
      let src = st.colInt(0)
      let dst = st.colInt(1)
      if src == dst: continue
      let ts = st.colInt(4)
      let raw = float32(st.colFloat(3))
      let w = effectiveWeight(raw, ts, now)
      if w < 1e-4'f32: continue
      let kind = parseRel(st.colText(2))
      let lo = min(src, dst)
      let hi = max(src, dst)
      let key = (lo shl 32) or hi
      var pi = cache.pairIdx.getOrDefault(key, -1)
      if pi < 0:
        pi = int32(cache.pairs.len)
        cache.pairIdx[key] = pi
        cache.pairs.add PairAcc(lo: lo, hi: hi, a: cache.slotFor(lo), b: cache.slotFor(hi), first: ts)
      let acc = addr cache.pairs[pi]
      acc.w += w
      acc.first = min(acc.first, ts)
      acc.kindW[kind] += w
      if src == lo: acc.fwd[kind] += w
      if ts >= recentFrom: cache.recent.add RecentRow(ts: ts, a: cache.slotFor(src), b: cache.slotFor(dst), w: raw)
    finalize(st)
    cache.lastRow = maxRow

  maxRow

proc heatAndBase(cache: EdgeCache, now: int64): tuple[heat, base: seq[float32]] =
  let nSlots = cache.slotOf.len
  let heatFrom = now - 48 * 3600
  let recentFrom = now - RiseDays * 86400
  # heat: the raw weight of the rows of the last 48 hours; base: the same for the 14 days before them (the rise
  # compares the two); rows that have left the window are dropped here
  var heat = newSeq[float32](nSlots)
  var base = newSeq[float32](nSlots)
  var kept = 0
  for r in cache.recent:
    if r.ts < recentFrom: continue
    cache.recent[kept] = r
    inc kept
    if r.ts >= heatFrom:
      heat[r.a] += r.w
      heat[r.b] += r.w
    else:
      base[r.a] += r.w
      base[r.b] += r.w
  cache.recent.setLen(kept)

  (heat, base)

proc loadVerdicts(s: Store): tuple[verdict: Table[int64, EntRating], relVerdict: Table[int64, RelRating]] =
  ## the stored AI verdicts on entities and on relations
  var verdict = initTable[int64, EntRating]()
  var relVerdict = initTable[int64, RelRating]()
  let av = s.db.prepare("SELECT entity_id, valid, kind, importance FROM em_ai")
  while av.step():
    verdict[av.colInt(0)] = EntRating(id: av.colInt(0), valid: av.colInt(1) != 0, kind: av.colText(2),
                                      importance: float32(av.colFloat(3)))
  finalize(av)
  let ar = s.db.prepare("SELECT lo, hi, relation_type, dir FROM em_ai_rel")
  while ar.step():
    relVerdict[(ar.colInt(0) shl 32) or ar.colInt(1)] =
      RelRating(lo: ar.colInt(0), hi: ar.colInt(1), kind: parseRel(ar.colText(2)), dir: int8(ar.colInt(3)))
  finalize(ar)
  (verdict, relVerdict)

proc loadNodeInfo(s: Store, cache: EdgeCache, heat, base: seq[float32], hidden: HashSet[int64],
                  verdict: Table[int64, EntRating], minMentions: int, withAuthors: bool): tuple[info: seq[NodeInfo], ok: seq[bool]] =
  ## entities that have relations and qualify, by slot; their names are not read here (25k strings per snapshot),
  ## only the nodes that make the cut get one
  let nSlots = cache.slotOf.len
  var info = newSeq[NodeInfo](nSlots)
  var ok = newSeq[bool](nSlots)
  let q = s.db.prepare("SELECT id, entity_type, first_seen, last_seen, mention_count FROM entities WHERE mention_count >= ?1")
  q.bindInt(1, minMentions)
  while q.step():
    let id = q.colInt(0)
    let sl = cache.slotOf.getOrDefault(id, -1)
    if sl < 0: continue
    var n = NodeInfo(id: id, kind: parseType(q.colText(1)), firstSeen: q.colInt(2),
                     lastSeen: q.colInt(3), mentions: int32(q.colInt(4)), heat: heat[sl],
                     rise: riseOf(heat[sl], base[sl]))
    if n.kind == etAuthor and not withAuthors: continue
    if id in hidden: continue                                  # the user said it is none
    if verdict.len > 0 and id in verdict:
      let v = verdict[id]
      if not v.valid: continue
      if v.kind.len > 0: n.kind = parseType(v.kind)
      if v.importance >= 0:
        n.rated = true
        n.importance = v.importance
    info[sl] = n
    ok[sl] = true
  finalize(q)
  (info, ok)

proc dominantRelation(acc: PairAcc, relVerdict: Table[int64, RelRating]): tuple[kind: RelKind, dir: int8] =
  ## a verb relation as soon as there is a real one, else plain co-occurrence; the AI's verdict refines a co-occurrence
  var kind = rkCo
  var best = 0.99'f32
  for k in [rkAcq, rkCrit, rkCoop]:
    if acc.kindW[k] > best:
      best = acc.kindW[k]
      kind = k
  if kind == rkCo and acc.kindW[rkWrote] > acc.kindW[rkCo]: kind = rkWrote   # a byline pair (it has no other rows)
  var dir = 0'i8
  if kind != rkCo:
    dir = if acc.fwd[kind] * 2 >= acc.kindW[kind]: 1'i8 else: 2'i8
  if kind == rkCo and relVerdict.len > 0:
    let key = (acc.lo shl 32) or acc.hi
    if key in relVerdict and relVerdict[key].kind != rkCo:
      kind = relVerdict[key].kind                  # the lo -> hi direction is a -> b (a is the smaller id)
      dir = relVerdict[key].dir
  (kind, dir)

proc loadSnapshot*(s: Store, now: int64, maxNodes = 1500, minMentions = 2, useAi = false, withAuthors = false): Snapshot =
  ## The strongest `maxNodes` entities with the edges between them, weights decayed to `now`.
  ## Entities mentioned fewer than `minMentions` times and edges below PruneTheta are left out.
  ## useAi: the stored AI verdicts apply - entities judged invalid vanish, types are corrected, the importance
  ## weighs into the ranking and plain co-occurrence edges take the relation the AI found.
  ## withAuthors: the people of the bylines are in it, too (else they take neither a slot nor a part in the layout).
  result.asOf = now
  result.totalEntities = s.count("SELECT COUNT(*) FROM entities WHERE entity_type <> 'AUTHOR'")
  result.articles = s.count("SELECT COUNT(*) FROM em_processed")
  let cache = s.edges
  discard updateEdgeCache(s, now)
  let nSlots = cache.slotOf.len
  let (heat, base) = heatAndBase(cache, now)
  var verdict = initTable[int64, EntRating]()
  var relVerdict = initTable[int64, RelRating]()
  if useAi: (verdict, relVerdict) = loadVerdicts(s)
  let bl = s.blocked()
  result.blockedIds = bl.ids
  result.blockedNames = bl.names
  let (info, ok) = loadNodeInfo(s, cache, heat, base, toHashSet(bl.ids), verdict, minMentions, withAuthors)
  var strength = newSeq[float32](nSlots)
  var has = newSeq[bool](nSlots)
  for acc in cache.pairs:
    if acc.w < PruneTheta: continue
    inc result.totalEdges
    if ok[acc.a] and ok[acc.b]:
      strength[acc.a] += acc.w
      strength[acc.b] += acc.w
      has[acc.a] = true
      has[acc.b] = true
  proc rank(sl: int): float32 =
    ## the ranking decides who makes the cut and who is named first: strength, tilted by the AI's importance (0.4 .. 1.6)
    if info[sl].rated: strength[sl] * (0.4'f32 + 0.12'f32 * info[sl].importance) else: strength[sl]
  var ranked: seq[(float32, int64, int32)]               # rank, entity id, slot
  for sl in 0 ..< nSlots:
    if has[sl]: ranked.add (rank(sl), info[sl].id, int32(sl))
  ranked.sort(proc(x, y: (float32, int64, int32)): int =
    let c = cmp(y[0], x[0])
    if c != 0: c else: cmp(x[1], y[1]))
  if ranked.len > maxNodes: ranked.setLen(maxNodes)
  let nameQ = s.db.prepare("SELECT canonical_name FROM entities WHERE id = ?1")
  var index = newSeq[int32](nSlots)
  for i in 0 ..< nSlots: index[i] = -1
  result.nodes = newSeqOfCap[NodeInfo](ranked.len)
  for r in ranked:
    let sl = int(r[2])
    var n = info[sl]
    n.strength = strength[sl]
    if n.id notin cache.names:
      reset(nameQ)
      nameQ.bindInt(1, n.id)
      if nameQ.step(): cache.names[n.id] = nameQ.colText(0)
    n.name = displayName(cache.names.getOrDefault(n.id))
    index[sl] = int32(result.nodes.len)
    result.nodes.add n
  finalize(nameQ)
  for acc in cache.pairs:
    if acc.w < PruneTheta: continue
    let ia = index[acc.a]
    let ib = index[acc.b]
    if ia < 0 or ib < 0: continue
    let (kind, dir) = dominantRelation(acc, relVerdict)
    result.edges.add EdgeInfo(a: ia, b: ib, w: acc.w, kind: kind, dir: dir, first: acc.first)
  # the order is that of the pairs' first appearance (rowid order): the same for a cached and a rebuilt cache
  (result.adjStart, result.adjEdge, result.adjOther) = buildAdjacency(result.nodes.len, result.edges)

proc headlines*(s: Store, entityId: int64, limit = 8): seq[Headline] =
  let st = s.db.prepare("SELECT title, url, publisher_domain, published_at, COALESCE(teaser, ''), COALESCE(image_url, '') FROM articles WHERE id IN " &
    "(SELECT article_id FROM entity_edges WHERE source_id = ?1 UNION SELECT article_id FROM entity_edges " &
    "WHERE target_id = ?1) ORDER BY published_at DESC LIMIT ?2")
  st.bindInt(1, entityId)
  st.bindInt(2, limit)
  while st.step():
    result.add Headline(title: st.colText(0), url: st.colText(1), domain: st.colText(2), publishedAt: st.colInt(3),
                        teaser: st.colText(4), imageUrl: st.colText(5))
  finalize(st)

proc articlesPerDay*(s: Store, entityId: int64, now: int64, days = 60): seq[int32] =
  ## How many articles mention the entity, by age in whole days (index 0 = the last 24 h); `days` entries.
  result = newSeq[int32](days)
  let st = s.db.prepare("SELECT CAST((?2 - published_at) / 86400 AS INTEGER) AS d, COUNT(*) FROM articles WHERE id IN " &
    "(SELECT article_id FROM entity_edges WHERE source_id = ?1 UNION SELECT article_id FROM entity_edges " &
    "WHERE target_id = ?1) AND published_at > ?2 - ?3 * 86400 GROUP BY d")
  st.bindInt(1, entityId)
  st.bindInt(2, now)
  st.bindInt(3, days)
  while st.step():
    let d = int(st.colInt(0))
    if d >= 0 and d < days: result[d] += int32(st.colInt(1))
    elif d < 0: result[0] += int32(st.colInt(1))             # stamped in the future: today
  finalize(st)

proc hopArticle*(s: Store, a, b: int64): tuple[article: Headline, count: int] =
  ## The newest article joining the entities `a` and `b` (either direction; title "" = none) and how many there are.
  let st = s.db.prepare("SELECT ar.title, ar.url, ar.publisher_domain, ar.published_at FROM articles ar WHERE ar.id IN " &
    "(SELECT article_id FROM entity_edges WHERE (source_id = ?1 AND target_id = ?2) OR (source_id = ?2 AND target_id = ?1)) " &
    "ORDER BY ar.published_at DESC, ar.id DESC")        # id breaks ties: the same article every time
  st.bindInt(1, a)
  st.bindInt(2, b)
  while st.step():
    if result.count == 0:
      result.article = Headline(title: st.colText(0), url: st.colText(1), domain: st.colText(2), publishedAt: st.colInt(3))
    inc result.count
  finalize(st)

proc sourcesOf*(s: Store, entityId: int64, limit = 6): tuple[domains: seq[string], counts: seq[int32], total: int32] =
  ## Which outlets report on the entity: its articles per publisher domain (the `limit` biggest) and their total.
  let st = s.db.prepare("SELECT publisher_domain, COUNT(*) AS n FROM articles WHERE id IN " &
    "(SELECT article_id FROM entity_edges WHERE source_id = ?1 UNION SELECT article_id FROM entity_edges " &
    "WHERE target_id = ?1) GROUP BY publisher_domain ORDER BY n DESC, publisher_domain")
  st.bindInt(1, entityId)
  while st.step():
    let n = int32(st.colInt(1))
    result.total += n
    if result.domains.len < limit:
      result.domains.add st.colText(0)
      result.counts.add n
  finalize(st)

proc aliasesOf*(s: Store, entityId: int64): seq[string] =
  let st = s.db.prepare("SELECT COALESCE(aliases_json,'') FROM entities WHERE id = ?1")
  st.bindInt(1, entityId)
  if st.step(): result = loadAliases(st.colText(0))
  finalize(st)

# ---- watch list --------------------------------------------------------------------------------------------------

proc maxEdgeRow(s: Store): int64 =
  let st = s.db.prepare("SELECT COALESCE(MAX(rowid), 0) FROM entity_edges")
  if st.step(): result = st.colInt(0)
  finalize(st)

proc setWatch*(s: Store, entityId: int64, on: bool) =
  ## Stars / unstars an entity. Only relations that arrive after the star are reported.
  let st = if on: s.db.prepare("INSERT OR IGNORE INTO em_watch (entity_id, since_row) VALUES (?1, ?2)")
           else: s.db.prepare("DELETE FROM em_watch WHERE entity_id = ?1")
  st.bindInt(1, entityId)
  if on: st.bindInt(2, s.maxEdgeRow())
  discard st.step()
  finalize(st)

proc watchedIds*(s: Store): seq[int64] =
  let st = s.db.prepare("SELECT entity_id FROM em_watch ORDER BY entity_id")
  while st.step(): result.add st.colInt(0)
  finalize(st)

proc watchEvents*(s: Store, limit = 50): seq[WatchEvent] =
  ## The newest typed relations of the watched entities that came in after they were starred (one per row, even
  ## when both ends are watched), newest first. None while a new analysis rebuilds the rows (they are no news).
  if s.rebaseDue: return
  let st = s.db.prepare("SELECT e.rowid, e.source_id, e.target_id, e.relation_type, a.title, a.url, a.published_at, " &
    "sa.canonical_name, ta.canonical_name FROM entity_edges e JOIN articles a ON a.id = e.article_id " &
    "JOIN entities sa ON sa.id = e.source_id JOIN entities ta ON ta.id = e.target_id " &
    "WHERE e.relation_type NOT IN ('CO_OCCURRENCE', 'WRITES_ABOUT') AND e.rowid > (SELECT COALESCE(MIN(since_row), 1 << 62) FROM em_watch) " &
    "AND EXISTS (SELECT 1 FROM em_watch w WHERE (w.entity_id = e.source_id OR w.entity_id = e.target_id) " &
    "AND e.rowid > w.since_row) ORDER BY e.rowid DESC LIMIT ?1")
  st.bindInt(1, limit)
  while st.step():
    result.add WatchEvent(row: st.colInt(0), a: st.colInt(1), b: st.colInt(2), kind: parseRel(st.colText(3)),
                          title: st.colText(4), url: st.colText(5), publishedAt: st.colInt(6),
                          aName: displayName(st.colText(7)), bName: displayName(st.colText(8)))
  finalize(st)

proc watchSeen*(s: Store): int64 =
  ## The highest event row the user has looked at.
  let st = s.db.prepare("SELECT row FROM em_watch_seen WHERE id = 1")
  if st.step(): result = st.colInt(0)
  finalize(st)

proc setWatchSeen*(s: Store, row: int64) =
  let st = s.db.prepare("INSERT INTO em_watch_seen (id, row) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET row = MAX(row, ?1)")
  st.bindInt(1, row)
  discard st.step()
  finalize(st)

proc reanalysing*(s: Store): bool = s.rebaseDue   ## a new analysis (AnalysisVersion) is under way

proc rebaseWatchIfDone*(s: var Store, now: int64) =
  ## After a new analysis (AnalysisVersion) all relation rows are new: the watch list starts from their end, so that
  ## they are not reported as news. Call when nothing is left to analyse.
  if not s.rebaseDue or s.hasUnprocessed(now): return
  s.db.exec("UPDATE em_watch SET since_row = (SELECT COALESCE(MAX(rowid), 0) FROM entity_edges)")
  s.db.exec("INSERT INTO em_watch_seen (id, row) VALUES (1, (SELECT COALESCE(MAX(rowid), 0) FROM entity_edges)) " &
            "ON CONFLICT(id) DO UPDATE SET row = excluded.row")
  s.db.exec("DELETE FROM em_meta WHERE key = 'rebase_watch'")
  s.db.exec(Schema)                                           # the indexes dropped for the new analysis
  s.rebaseDue = false

# ---- the user's corrections -------------------------------------------------------------------------------------

proc setBlocked*(s: var Store, entityId: int64, on: bool) =
  ## "Not an entity": left out of every snapshot (on), or shown again. Nothing is deleted. Shown again also overrides
  ## the AI: its verdict becomes valid and the name leaves the deny list.
  let st = if on: s.db.prepare("INSERT OR IGNORE INTO em_blocked (entity_id) VALUES (?1)")
           else: s.db.prepare("DELETE FROM em_blocked WHERE entity_id = ?1")
  st.bindInt(1, entityId)
  discard st.step()
  finalize(st)
  if on: return
  let ai = s.db.prepare("UPDATE em_ai SET valid = 1 WHERE entity_id = ?1")
  ai.bindInt(1, entityId)
  discard ai.step()
  finalize(ai)
  let q = s.db.prepare("SELECT canonical_name FROM entities WHERE id = ?1")
  q.bindInt(1, entityId)
  let name = if q.step(): q.colText(0) else: ""
  finalize(q)
  if name.len == 0: return
  let rm = s.db.prepare("DELETE FROM em_ai_reject WHERE name = ?1")
  rm.bindText(1, name)
  discard rm.step()
  finalize(rm)
  s.rejected.excl name

proc setType*(s: var Store, entityId: int64, kind: EntityType) =
  ## The user's type for an entity. It stays: later mentions keep the type of the entity, and an AI verdict on the
  ## type of this entity no longer applies.
  let q = s.db.prepare("SELECT canonical_name FROM entities WHERE id = ?1")
  q.bindInt(1, entityId)
  let name = if q.step(): q.colText(0) else: ""
  finalize(q)
  if name.len == 0: return
  let st = s.db.prepare("UPDATE entities SET entity_type = ?2 WHERE id = ?1")
  st.bindInt(1, entityId); st.bindText(2, typeNames[kind])
  discard st.step()
  finalize(st)
  let ut = s.db.prepare("INSERT OR IGNORE INTO em_user_type (entity_id) VALUES (?1)")
  ut.bindInt(1, entityId)
  discard ut.step()
  finalize(ut)
  s.retype.excl name
  let ai = s.db.prepare("UPDATE em_ai SET kind = '' WHERE entity_id = ?1")
  ai.bindInt(1, entityId)
  discard ai.step()
  finalize(ai)
  if name in s.ents: s.ents[name].kind = kind
  if kind == etPerson: s.registerPerson(name)

# ---- merging duplicates -----------------------------------------------------------------------------------------

proc mergeEntities*(s: var Store, keep, drop: int64): bool =
  ## Merges the entity `drop` into `keep`: its relation rows, mentions, first/last seen, its name as an alias, a star
  ## on the watch list. Later articles that name it go to `keep` directly (em_merged). False if one of them is gone.
  if keep == drop: return false
  let db = s.db                                    # the helpers below may not capture the var Store
  type Row = tuple[name: string, aliases: seq[string], first, last, mentions: int64]
  proc row(id: int64): (bool, Row) =
    let st = db.prepare("SELECT canonical_name, COALESCE(aliases_json, ''), first_seen, last_seen, mention_count " &
      "FROM entities WHERE id = ?1")
    st.bindInt(1, id)
    if st.step():
      result = (true, (st.colText(0), loadAliases(st.colText(1)), st.colInt(2), st.colInt(3), st.colInt(4)))
    finalize(st)
  let (okK, k) = row(keep)
  let (okD, d) = row(drop)
  if not okK or not okD: return false
  var aliases = @[d.name]
  for a in k.aliases & d.aliases:
    if a != k.name and a notin aliases: aliases.add a
  if aliases.len > MaxAliases: aliases.setLen(MaxAliases)
  proc run(sql: string, ints: openArray[int64], text = "") =
    let st = db.prepare(sql)
    for i, v in ints: st.bindInt(i + 1, v)
    if text.len > 0: st.bindText(ints.len + 1, text)
    discard st.step()
    finalize(st)
  s.db.exec("BEGIN")
  try:
    # the rows of `drop` again with `keep` in its place (a pair of the two would point at itself: dropped)
    run("INSERT OR IGNORE INTO entity_edges (source_id, target_id, relation_type, weight, last_updated, article_id) " &
        "SELECT CASE WHEN source_id = ?2 THEN ?1 ELSE source_id END, CASE WHEN target_id = ?2 THEN ?1 ELSE target_id END, " &
        "relation_type, weight, last_updated, article_id FROM entity_edges WHERE (source_id = ?2 OR target_id = ?2) " &
        "AND NOT (source_id IN (?1, ?2) AND target_id IN (?1, ?2))", [keep, drop])
    run("DELETE FROM entity_edges WHERE source_id = ?1 OR target_id = ?1", [drop])
    run("UPDATE entities SET first_seen = MIN(first_seen, ?2), last_seen = MAX(last_seen, ?3), " &
        "mention_count = mention_count + ?4, aliases_json = ?5 WHERE id = ?1", [keep, d.first, d.last, d.mentions],
        $(%aliases))
    run("INSERT OR IGNORE INTO em_watch (entity_id, since_row) SELECT ?1, since_row FROM em_watch WHERE entity_id = ?2",
        [keep, drop])
    run("UPDATE em_merged SET into_id = ?1 WHERE into_id = ?2", [keep, drop])
    run("INSERT OR REPLACE INTO em_merged (name, into_id) VALUES (?2, ?1)", [keep], d.name)
    run("DELETE FROM em_ai_rel WHERE lo = ?1 OR hi = ?1", [drop])
    run("DELETE FROM entities WHERE id = ?1", [drop])
    s.db.exec("COMMIT")
  except CatchableError:
    s.db.exec("ROLLBACK")
    raise
  # the memory follows: names, surnames, the merge table, and the edge cache is built anew on the next snapshot
  s.ents.del(d.name)
  if k.name in s.ents: s.ents[k.name].aliases = aliases
  s.merged[d.name] = k.name
  for name, into in s.merged.mpairs:
    if into == d.name: into = k.name
  for key, person in s.surnames.mpairs:
    if person == d.name: person = k.name
  s.edges.names.del(drop)
  s.edges.fullAt = 0
  true

proc dismissMerge*(s: Store, a, b: int64) =
  ## The user says `a` and `b` are not the same: no merge hint for them again.
  let st = s.db.prepare("INSERT OR IGNORE INTO em_merge_no (lo, hi) VALUES (?1, ?2)")
  st.bindInt(1, min(a, b)); st.bindInt(2, max(a, b))
  discard st.step()
  finalize(st)

proc mergeDismissed*(s: Store): HashSet[int64] =
  ## The pairs of dismissMerge as (lo shl 32) or hi (hints.pairKey).
  let st = s.db.prepare("SELECT lo, hi FROM em_merge_no")
  while st.step(): result.incl (st.colInt(0) shl 32) or st.colInt(1)
  finalize(st)

# ---- AI verdicts ------------------------------------------------------------------------------------------------

proc ratedAt*(s: Store): Table[int64, int64] =
  ## entity id -> when the AI judged it
  let st = s.db.prepare("SELECT entity_id, rated_at FROM em_ai")
  while st.step(): result[st.colInt(0)] = st.colInt(1)
  finalize(st)

proc ratedPairs*(s: Store): HashSet[int64] =
  ## pair key ((lo shl 32) or hi) of every pair the AI has judged
  let st = s.db.prepare("SELECT lo, hi FROM em_ai_rel")
  while st.step(): result.incl (st.colInt(0) shl 32) or st.colInt(1)
  finalize(st)

proc aiCounts*(s: Store): tuple[rated, hidden: int] =
  result.rated = s.count("SELECT COUNT(*) FROM em_ai WHERE valid = 1 AND importance >= 0")
  result.hidden = s.count("SELECT COUNT(*) FROM em_ai WHERE valid = 0")

proc addAiUsage*(s: Store, requests, inTok, outTok: int) =
  ## Lifetime token counter of this database.
  s.db.exec("INSERT OR IGNORE INTO em_ai_usage (id, requests, in_tokens, out_tokens) VALUES (1, 0, 0, 0)")
  let st = s.db.prepare("UPDATE em_ai_usage SET requests = requests + ?1, in_tokens = in_tokens + ?2, " &
    "out_tokens = out_tokens + ?3 WHERE id = 1")
  st.bindInt(1, requests)
  st.bindInt(2, inTok)
  st.bindInt(3, outTok)
  discard st.step()
  finalize(st)

proc aiUsage*(s: Store): tuple[requests, inTok, outTok: int] =
  let st = s.db.prepare("SELECT requests, in_tokens, out_tokens FROM em_ai_usage WHERE id = 1")
  if st.step(): result = (int(st.colInt(0)), int(st.colInt(1)), int(st.colInt(2)))
  finalize(st)

proc saveRatings*(s: var Store, list: seq[EntRating], now: int64) =
  ## An entity judged invalid also goes on the deny list (em_ai_reject) so that a new analysis does not create it again -
  ## unless the user set its type, starred it or showed it again; a valid verdict takes the name off the list.
  var added, removed: seq[string]
  s.db.exec("BEGIN")
  try:
    let st = s.db.prepare("INSERT OR REPLACE INTO em_ai (entity_id, valid, kind, importance, rated_at) " &
      "SELECT ?1, ?2, ?3, ?4, ?5 WHERE EXISTS (SELECT 1 FROM entities WHERE id = ?1)")
    let nm = s.db.prepare("SELECT canonical_name, entity_type = 'AUTHOR' OR id IN (SELECT entity_id FROM em_user_type) " &
      "OR id IN (SELECT entity_id FROM em_watch) FROM entities WHERE id = ?1")
    let rej = s.db.prepare("INSERT OR REPLACE INTO em_ai_reject (name, reason, rated_at) VALUES (?1, ?2, ?3)")
    let unrej = s.db.prepare("DELETE FROM em_ai_reject WHERE name = ?1")
    for r in list:
      st.bindInt(1, r.id)
      st.bindInt(2, if r.valid: 1 else: 0)
      st.bindText(3, r.kind)
      st.bindFloat(4, r.importance)
      st.bindInt(5, now)
      discard st.step()
      reset(st)
      if r.importance < 0 and r.valid: continue              # not judged: nothing to learn
      nm.bindInt(1, r.id)
      var name = ""
      var keep = false
      if nm.step(): (name = nm.colText(0); keep = nm.colInt(1) != 0)
      reset(nm)
      if name.len == 0: continue
      if not r.valid and not keep:
        rej.bindText(1, name); rej.bindText(2, r.reason); rej.bindInt(3, now)
        discard rej.step()
        reset(rej)
        added.add name
      elif r.valid:
        unrej.bindText(1, name)
        discard unrej.step()
        reset(unrej)
        removed.add name
    for p in [st, nm, rej, unrej]: finalize(p)
    s.db.exec("COMMIT")
  except CatchableError:
    s.db.exec("ROLLBACK")
    raise
  for n in added: s.rejected.incl n
  for n in removed: s.rejected.excl n

proc rejectedNames*(s: Store): seq[tuple[name, reason: string]] =
  ## The deny list, newest first (for inspect_db).
  let st = s.db.prepare("SELECT name, reason FROM em_ai_reject ORDER BY rated_at DESC, name")
  while st.step(): result.add (st.colText(0), st.colText(1))
  finalize(st)

proc unratedCandidates*(s: Store, minMentions, limit: int): seq[tuple[id: int64, name: string, kind: EntityType, mentions: int]] =
  ## Entities nobody judged yet (the most mentioned first): the AI sweeps beyond the strongest nodes with them.
  let st = s.db.prepare("SELECT id, canonical_name, entity_type, mention_count FROM entities WHERE mention_count >= ?1 " &
    "AND entity_type <> 'AUTHOR' AND id NOT IN (SELECT entity_id FROM em_ai) AND id NOT IN (SELECT entity_id FROM em_blocked) " &
    "ORDER BY mention_count DESC, id LIMIT ?2")
  st.bindInt(1, minMentions); st.bindInt(2, limit)
  while st.step(): result.add (st.colInt(0), st.colText(1), parseType(st.colText(2)), int(st.colInt(3)))
  finalize(st)

proc saveRelRatings*(s: Store, list: seq[RelRating], now: int64) =
  s.db.exec("BEGIN")
  try:
    let st = s.db.prepare("INSERT OR REPLACE INTO em_ai_rel (lo, hi, relation_type, dir, rated_at) VALUES (?1, ?2, ?3, ?4, ?5)")
    for r in list:
      st.bindInt(1, r.lo)
      st.bindInt(2, r.hi)
      st.bindText(3, relNames[r.kind])
      st.bindInt(4, r.dir)
      st.bindInt(5, now)
      discard st.step()
      reset(st)
    finalize(st)
    s.db.exec("COMMIT")
  except CatchableError:
    s.db.exec("ROLLBACK")
    raise

proc pairHeadlines*(s: Store, a, b: int64, limit = 2): seq[string] =
  ## Titles of the articles in which both entities appear, newest first.
  let st = s.db.prepare("SELECT title FROM articles WHERE id IN (SELECT article_id FROM entity_edges WHERE " &
    "(source_id = ?1 AND target_id = ?2) OR (source_id = ?2 AND target_id = ?1)) ORDER BY published_at DESC LIMIT ?3")
  st.bindInt(1, a)
  st.bindInt(2, b)
  st.bindInt(3, limit)
  while st.step(): result.add st.colText(0)
  finalize(st)

proc rawDb*(s: Store): PDb = s.db      ## for tests that insert articles
