## SignalGrid's side of the feeddaemon link: rows of the daemon's feeds.db become Stories (same id as the own
## parser's, so a switch between the ways never duplicates), and feeds.txt travels both ways with the daemon's list.
## Which way fetches is decided by feedlink; nothing here talks to the pipe.
import std/[strutils, json, sets]
from std/unicode import runeLen, runeOffset
import feedsdb, feedbackend, feedadapter, daemonclient
import types, http

const
  DaemonAppId* = "signalgrid"
  MaxFeeds* = 64

proc truncRunes(text: string, n: int): string =
  if text.runeLen <= n: text else: text[0 ..< text.runeOffset(n)] & "…"

proc toStory*(row: DbArticle, feed: int32, now: int64): Story =
  let published = if row.publishedAt <= 0 or row.publishedAt > now: now else: row.publishedAt
  let title = truncRunes(if row.title.len > 0: row.title else: row.url, 300)
  Story(id: fnv64(row.feedUrl & "|" & (if row.guid.len > 0: row.guid else: row.url & title)),
        feed: feed, t: published, title: title, link: row.url, summary: truncRunes(row.summary, 500))

proc toEntries*(feeds: seq[Feed]): seq[FeedEntry] =
  for feed in feeds: result.add FeedEntry(url: feed.url, name: feed.name, enabled: true)

proc hostName(url: string): string =
  var s = url
  let schemeEnd = s.find("://")
  if schemeEnd >= 0: s = s[schemeEnd + 3 .. ^1]
  s = s.split({'/', '?', ':'})[0]
  if s.startsWith("www."): s = s[4 .. ^1]
  s

proc adoptDaemonFeeds*(feeds: var seq[Feed], list: seq[FeedEntry], color: proc (name: string): uint32,
                       dropped: HashSet[string]): bool =
  ## Enabled feeds the daemon holds and feeds.txt lacks are appended (category MISC). True if the list grew.
  ## `dropped`: urls removed from feeds.txt by hand since the last run; they are unsubscribed, not taken back.
  for entry in list:
    if not entry.enabled or feeds.len >= MaxFeeds or entry.url in dropped: continue
    var known = false
    for feed in feeds:
      if feed.url == entry.url: known = true
    if known: continue
    let name = if entry.name.len > 0: entry.name else: hostName(entry.url)
    feeds.add Feed(cat: "MISC", name: name, url: entry.url, color: color(name))
    result = true

proc readDaemonRows*(afterRowid: int64, path: string): tuple[rows: seq[DbArticle], lastRowid: int64] =
  drainDaemonRows(path, afterRowid)

proc applyInfo*(feed: var Feed, i: FeedInfo, now: int64) =
  ## The daemon's view of one feed in the status columns (ok / error, last fetch).
  if i.lastFetch.len == 0:
    feed.status = fsNew
  elif i.disabled or (i.hasState and i.consecutiveErrors > 0):
    feed.status = fsErr
    feed.err = if i.disabled: "disabled by the daemon" else: "HTTP " & $i.httpStatus & ", " & $i.consecutiveErrors & " errors"
  else:
    feed.status = fsOk
    feed.err = ""
  feed.lastFetch = now

proc remoteCall*(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  ## The external feeddaemon over HTTP: POST <url>/rpc with a bearer token, answered like the pipe client
  ## (a transport failure is "daemon not reachable"). Blocks up to the timeout: the feedlink thread only.
  {.cast(gcsafe).}:
    let reply = httpPostJson(url.strip(chars = {'/'}, leading = false) & "/rpc", token, $req, insecure)
    if reply.err.len > 0: return unreachable()
    if reply.status == 401: return %*{"ok": false, "error": "invalid or missing token"}
    try:
      result = parseJson(reply.body)
      if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result = %*{"ok": false, "error": "HTTP " & $reply.status}

proc checkRemote*(url, token: string, insecure: bool): string =
  ## For `:daemon test`: a ping with the token. "" = fine, else the reason. Background thread only.
  {.cast(gcsafe).}:
    let reply = httpPostJson(url.strip(chars = {'/'}, leading = false) & "/rpc", token, """{"action":"ping"}""", insecure)
    if reply.err.len > 0:
      return if reply.err.endsWith("12175"): "certificate not trusted (use `insecure`)"
             elif reply.err.endsWith("12029"): "not reachable (connection refused)"
             else: "not reachable (" & reply.err & ")"
    if reply.status == 401: return "invalid or missing token"
    try:
      let j = parseJson(reply.body)
      if j.isOk: return ""
      return j.errorText
    except CatchableError:
      return "HTTP " & $reply.status
