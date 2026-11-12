## StoryArc's side of the feeddaemon link: rows of the daemon's feeds.db become Articles, the feed list is shared
## with the daemon by index (Article.feed points into feedUrls). The fetching itself (daemon or own) is chosen by
## feedlink; nothing here knows the pipe.
import std/[sets, hashes, os, json, strutils]
import feedsdb, feedbackend, feedadapter, daemonclient
import feedcore/http
import model, store

const DaemonAppId* = "storyarc"

proc daemonDbPath*(): string = appDir() / "feeds.db"

proc feedIndex*(feedUrls: var seq[string], url: string): int16 =
  ## Index into feedUrls; a feed only the daemon knows is appended, so stored indices stay valid.
  for i, address in feedUrls:
    if address == url: return int16(i)
  feedUrls.add url
  int16(feedUrls.high)

proc toEntries*(feedUrls: seq[string]): seq[FeedEntry] =
  for url in feedUrls: result.add FeedEntry(url: url, name: "", enabled: true)

proc adoptDaemonFeeds*(feedUrls: var seq[string], list: seq[FeedEntry]): bool =
  ## Enabled feeds the daemon holds and StoryArc lacks are appended. True if the list grew.
  let before = feedUrls.len
  for entry in list:
    if entry.enabled: discard feedIndex(feedUrls, entry.url)
  feedUrls.len != before

proc toArticle*(row: DbArticle, feedUrls: var seq[string]): Article =
  Article(ts: if row.publishedAt > 0: row.publishedAt else: row.fetchedAt, feed: feedIndex(feedUrls, row.feedUrl),
          link: row.url, title: row.title, snippet: row.summary, parent: -1)

proc mergeRows*(rows: seq[DbArticle], arts: var seq[Article], seen: var HashSet[Hash], feedUrls: var seq[string]): int =
  ## Adds the rows to `arts` unless their link is already known; the number added.
  for row in rows:
    if row.url.len == 0 or row.title.len == 0: continue
    let article = toArticle(row, feedUrls)
    if not seen.containsOrIncl(hash(article.link)):
      arts.add article
      inc result

proc mergeDaemonRows*(path: string, afterRowid: int64, arts: var seq[Article], seen: var HashSet[Hash],
                      feedUrls: var seq[string]): tuple[added: int, lastRowid: int64] =
  ## Everything the local daemon delivered into feeds.db after `afterRowid`.
  let (rows, last) = drainDaemonRows(path, afterRowid)
  (mergeRows(rows, arts, seen, feedUrls), last)

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  ## The external feeddaemon over HTTP: POST <url>/rpc with a bearer token, answered like the pipe client
  ## (a transport failure is "daemon not reachable"). Blocks for up to the timeout: background threads only.
  var session: HttpSession
  try:
    session = openSession("StoryArc/1.0")
    let response = httpPostJson(session, url & "/rpc", 6000, $req, token, insecure)
    if response.statusCode == 401: return %*{"ok": false, "error": "invalid or missing token"}
    try:
      result = parseJson(response.body)
      if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result = %*{"ok": false, "error": "HTTP " & $response.statusCode}
  except CatchableError as e:
    # 12175 = the TLS certificate was refused, 12029 = connection refused; other failures read as "not reachable"
    result = if "12175" in e.msg: %*{"ok": false, "error": "certificate not trusted (tick \"Accept untrusted certificate\")"}
             else: unreachable()
  finally:
    if session != nil: closeSession(session)

proc checkRemote*(url, token: string, insecure: bool): string =
  ## "Test connection": a ping with the token. "" = fine, else the reason. Background thread only.
  let reply = remoteCall(url, token, insecure, %*{"action": "ping"})
  if reply.isOk: "" else: reply.errorText
