## Article source: read-only reader for EchoChamber's matrix.db, a small text
## cache of fetched full pages, and the page fetcher (feedcore HTTP + htmltext).
## The HTTP backend (winhttp_backend / stdhttp_backend) is chosen by feedcore/http.
import std/[os, tables]
import sqlite
import ./htmltext
import feedcore/[http, charset]

const
  MinFullText* = 400            ## shorter extractions count as failed
  UserAgent = "NewsGist/1.0"

type ArticleRow* = object
  id*, title*, url*, domain*, teaser*, content*: string
  publishedAt*: int64

proc dataDir(): string =
  when defined(windows):
    getEnv("APPDATA")
  else:
    getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share")

proc matrixPath*(): string =
  ## NEWSGIST_MATRIX overrides; default is EchoChamber's database.
  getEnv("NEWSGIST_MATRIX", dataDir() / "echochamber" / "matrix.db")

proc cachePath*(): string =
  getEnv("NEWSGIST_CACHE", dataDir() / "newsgist" / "cache.db")

proc listArticles*(path: string, limit = 300): seq[ArticleRow] =
  ## Newest articles first. Raises SqliteError if the database cannot be opened.
  if not fileExists(path): raise newException(SqliteError, "not found: " & path)
  let db = openDb(path, readOnly = true)
  defer: db.close()
  let st = db.prepare("SELECT id, title, url, publisher_domain, teaser, content_clean, " &
    "published_at FROM articles ORDER BY published_at DESC LIMIT ?1")
  defer: st.finalize()
  st.bindInt(1, limit)
  while st.step():
    result.add ArticleRow(id: st.colText(0), title: st.colText(1), url: st.colText(2),
      domain: st.colText(3), teaser: st.colText(4), content: st.colText(5),
      publishedAt: st.colInt(6))

proc openCache(path: string): PDb =
  createDir(parentDir(path))
  result = openDb(path)
  result.exec("CREATE TABLE IF NOT EXISTS pages(url TEXT PRIMARY KEY, fetched_at INTEGER, text TEXT NOT NULL)")

proc cachedText*(path, url: string): string =
  ## "" when the page is not cached (or the cache is unusable).
  try:
    let db = openCache(path)
    defer: db.close()
    let st = db.prepare("SELECT text FROM pages WHERE url = ?1")
    defer: st.finalize()
    st.bindText(1, url)
    if st.step(): result = st.colText(0)
  except CatchableError: discard

proc storeText*(path, url, text: string, now: int64) =
  try:
    let db = openCache(path)
    defer: db.close()
    let st = db.prepare("INSERT OR REPLACE INTO pages(url, fetched_at, text) VALUES(?1, ?2, ?3)")
    defer: st.finalize()
    st.bindText(1, url)
    st.bindInt(2, now)
    st.bindText(3, text)
    discard st.step()
  except CatchableError: discard

proc fetchFullText*(url: string, timeoutSec = 15): string =
  ## Article body text of the page, or "" when the fetch fails or the page has
  ## too little text. Never raises; safe on a worker thread.
  var session: HttpSession
  try:
    session = openSession(UserAgent, "")
    let resp = httpGet(session, url, timeoutSec * 1000)
    if resp.statusCode != 200: return ""
    let cs = detectCharset(resp.headers.getOrDefault("content-type", ""),
                           resp.body[0 ..< min(1024, resp.body.len)])
    let text = extractText(transcodeToUtf8(resp.body, cs))
    if text.len >= MinFullText: result = text
  except CatchableError: discard
  finally:
    if session != nil: closeSession(session)
