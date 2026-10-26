## The board's side of the feeddaemon link: what comes out of the daemon's feeds.db becomes Headlines for the
## existing merge pipeline (store.mergeNew), and the feed list travels both ways between feeds.json and the daemon.
## The fetching itself (daemon or feedcore) is chosen by feedlink; nothing here knows the pipe.
import std/[times, os, strutils, json]
import feedsdb, feedbackend, feedadapter, daemonclient
import feedcore/http
import ./[model, config, i18n]

const DaemonAppId* = "newsboard"

proc daemonDbPath*(): string = dataDir() / "feeds.db"

proc toHeadline*(a: DbArticle): Headline =
  Headline(title: a.title, link: a.url, summary: a.summary, imageUrl: a.imageUrl, body: a.content,
           feedTitle: a.feedTitle, author: a.author, published: a.publishedRfc822,
           publishedTime: fromUnix(a.publishedAt), guid: a.guid, feedUrl: a.feedUrl)

proc readDaemonArticles*(afterRowid: int64, path = daemonDbPath()): tuple[headlines: seq[Headline], lastRowid: int64] =
  ## Everything the daemon delivered after `afterRowid`; the caller merges (duplicates are dropped there by key).
  let (rows, last) = drainDaemonRows(path, afterRowid)
  result.lastRowid = last
  for row in rows: result.headlines.add row.toHeadline()

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  ## The external feeddaemon over HTTP: POST <url>/rpc with a bearer token, answered like the pipe client
  ## (a transport failure is "daemon not reachable"). Blocks for up to the timeout: background threads only.
  var session: HttpSession
  try:
    session = openSession("Newsboard/1.0")
    let response = httpPostJson(session, url & "/rpc", 6000, $req, token, insecure)
    if response.statusCode == 401: return %*{"ok": false, "error": "invalid or missing token"}
    try:
      result = parseJson(response.body)
      if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result = %*{"ok": false, "error": "HTTP " & $response.statusCode}
  except CatchableError:
    result = unreachable()
  finally:
    if session != nil: closeSession(session)

proc checkRemote*(url, token: string, insecure: bool): tuple[ok: bool, message: string] =
  ## For the settings dialog's "Test connection": a ping with the token. Background thread only.
  let r = remoteCall(url, token, insecure, %*{"action": "ping"})
  if r.isOk: return (true, "")
  if r.errorText != NotReachable: return (false, r.errorText)
  var session: HttpSession
  try:
    session = openSession("Newsboard/1.0")
    discard httpPostJson(session, url & "/rpc", 6000, "{}", token, insecure)
    result = (false, "not reachable")
  except CatchableError as e:
    # 12175 = the TLS certificate was refused (untrusted / wrong name)
    result = (false, if "12175" in e.msg: "certificate not trusted (see \"Ignore certificate errors\")"
                     elif "12029" in e.msg: "not reachable (connection refused)"
                     else: "not reachable (" & e.msg & ")")
  finally:
    if session != nil: closeSession(session)

proc toEntries*(cfg: FeedsConfig): seq[FeedEntry] =
  for f in cfg.feeds: result.add FeedEntry(url: f.url, name: f.name, enabled: f.enabled)

proc adoptDaemonFeeds*(cfg: var FeedsConfig, list: seq[FeedEntry]): bool =
  ## The daemon's list is authoritative in daemon mode: feeds it holds that feeds.json lacks are added, enabled
  ## feeds it no longer holds are switched off (a feed the reader disabled stays as it is). True if anything changed.
  adoptFeedList(cfg.feeds, list,
    urlOf = proc (f: FeedDef): string = f.url,
    isEnabled = proc (f: FeedDef): bool = f.enabled,
    setEnabled = proc (f: var FeedDef, enabled: bool) = f.enabled = enabled,
    make = proc (url, name: string): FeedDef = FeedDef(url: url, name: name, enabled: true),
    fillName = proc (f: var FeedDef, name: string): bool =
      if f.name.len == 0: f.name = name; true else: false)

proc localizeFeedText*(text: string): string =
  ## The feed-source line comes from the shared feeddaemonclient, which writes English. Its known phrases are
  ## replaced by their translations; a reason inside parentheses and unknown parts stay as they are.
  result = text
  for (german, translated) in [
      ("Feed daemon no longer reachable – built-in fetching active", tr("Feed daemon no longer reachable – built-in fetching active")),
      ("Feed daemon found – switching to the feed daemon", tr("Feed daemon found – switching to the feed daemon")),
      ("Built-in fetching", tr("Built-in fetching")), ("Feed daemon active", tr("Feed daemon active")),
      (" · waiting for sign-in", " · " & tr("waiting for sign-in")), (" · last fetch ", " · " & tr("last fetch") & " "),
      (" feeds · ", " " & tr("feeds") & " · "), (" unacknowledged", " " & tr("unacknowledged")), ("none yet", tr("none yet")),
      ("daemon switched off", tr("daemon switched off")), ("daemon not found", tr("daemon not found")),
      ("External feed daemon active", tr("External feed daemon active"))]:
    result = result.replace(german, translated)

proc feedLines*(info: seq[FeedInfo]): seq[string] =
  ## The daemon's view of each feed, for the debug report.
  for i in info:
    var line = "  " & (if i.disabled: "[ ] " else: "[x] ") & (if i.name.len > 0: i.name else: i.url)
    line.add "\n      " & trf("last fetch: {0}, articles at the daemon: {1}",
                              (if i.lastFetch.len > 0: formatLastRun(i.lastFetch) else: tr("none yet")), i.articles)
    if i.hasState:
      line.add ", " & trf("HTTP {0}, consecutive errors: {1}", i.httpStatus, i.consecutiveErrors)
      if i.disabled: line.add ", " & tr("DISABLED AUTOMATICALLY")
    result.add line
