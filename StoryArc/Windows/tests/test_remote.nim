## The external feeddaemon: settings.txt keeps the way, address and token (DPAPI-encrypted), the old feeds.txt marker
## still counts, the HTTP transport reports a closed port as "not reachable", and StoryArc's merge takes the articles
## the remote link pulls (a scripted server instead of a network, through the real feedlink thread).
## Run: nim c -r tests/test_remote.nim   (from StoryArc/Windows)
import std/[json, os, sets, hashes, strutils, monotimes, times]
import feedlink, feedbackend, daemonclient, feedsdb
import model, store, daemonfeed

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

let dir = getTempDir() / "storyarc_test_remote_" & $getCurrentProcessId()
removeDir(dir)
createDir(dir)
putEnv("STORYARC_DIR", dir)

# --- settings
check normalizeDaemonUrl("host:8766/") == "http://host:8766", "scheme added, slash dropped"
check normalizeDaemonUrl(" https://h:1/rpc/ ") == "https://h:1", "pasted /rpc dropped"
check normalizeDaemonUrl("") == "", "empty stays empty"

check loadSettings().daemon == dsAuto, "default: local daemon when it runs"
writeFile(dir / "feeds.txt", "# one feed URL per line\n# feedDaemon=never\nhttp://a\n")
check loadSettings().daemon == dsNever, "older feeds.txt marker still counts without a settings key"

var settings = loadSettings()
settings.daemon = dsRemote
settings.daemonUrl = "feeds.example:8766"
settings.daemonToken = "secret-token"
settings.daemonInsecure = true
saveSettings(settings)
let text = readFile(dir / "settings.txt")
check "secret-token" notin text and "daemonToken=dpapi:" in text, "token stored encrypted"
let loaded = loadSettings()
check loaded.daemon == dsRemote, "remote way read back (settings key wins over the feeds.txt marker)"
check loaded.daemonUrl == "http://feeds.example:8766" and loaded.daemonToken == "secret-token" and loaded.daemonInsecure,
      "address, token and certificate flag read back"
check loaded.glass == settings.glass and loaded.panel == settings.panel, "other settings unchanged"

# --- the HTTP transport
let reply = remoteCall("http://127.0.0.1:1", "tok", false, %*{"action": "ping"})
check not reply.isOk and reply.errorText == NotReachable, "closed port: not reachable (" & $reply & ")"
check checkRemote("http://127.0.0.1:1", "tok", false).len > 0, "test connection names a reason"

# --- remote link -> StoryArc's merge
var ackedShared: int64   # written by the link thread, read here once it is idle

proc fakeServer(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  {.cast(gcsafe).}:
    if token != "good": return %*{"ok": false, "error": "invalid or missing token"}
    case req{"action"}.getStr()
    of "ping": %*{"ok": true}
    of "register": %*{"ok": true, "acked_up_to": 0, "delivered_up_to": 0}
    of "list_feeds": %*{"ok": true, "feeds": [{"url": "http://a/feed", "name": "A", "articles": 2}]}
    of "status": %*{"ok": true, "apps": [{"app_id": "storyarc", "feeds": 1, "delivered_up_to": 2,
                                          "acked_up_to": ackedShared, "unacked": 2 - ackedShared}]}
    of "articles":
      if req{"after_id"}.getBiggestInt() >= 2: %*{"ok": true, "articles": [], "last_id": 2, "more": false}
      else: %*{"ok": true, "last_id": 2, "more": false, "articles": [
        {"id": 1, "url": "http://a/1", "feed_url": "http://a/feed", "feed_title": "A", "title": "One", "guid": "1",
         "summary": "s", "content": "", "image_url": "", "published_at": 1000},
        {"id": 2, "url": "http://a/2", "feed_url": "http://a/feed", "feed_title": "A", "title": "Two", "guid": "2",
         "summary": "", "content": "", "image_url": "", "published_at": 2000}]}
    of "ack":
      ackedShared = req{"up_to_id"}.getBiggestInt()
      %*{"ok": true, "acked_up_to": ackedShared, "delivered_up_to": 2}
    else: %*{"ok": true}

block:
  var feedUrls = @["http://a/feed"]
  var arts: seq[Article]
  var seen: HashSet[Hash]
  startLink(LinkConfig(appId: DaemonAppId, workDir: dir, intervalMinutes: 30, setting: dsRemote, remoteUrl: "http://x",
                       remoteToken: "good", remoteCall: fakeServer, feeds: toEntries(feedUrls)))
  var gotData = false
  let deadline = getMonoTime() + initDuration(seconds = 20)
  while not gotData and getMonoTime() < deadline:
    let (ok, event) = linkPoll()
    if not ok:
      sleep(20)
      continue
    if event.newData:
      check event.mode == fmDaemon, "remote articles arrive in daemon mode"
      check mergeRows(event.articles, arts, seen, feedUrls) == 2, "both pulled articles merged"
      linkAck(event.upTo)
      gotData = true
  check gotData, "the remote link delivered articles"
  check arts.len == 2 and arts[0].title == "One" and arts[1].ts == 2000 and arts[0].feed == 0, "articles mapped to the feed"
  check mergeRows(@[DbArticle(url: "http://a/1", title: "One", feedUrl: "http://a/feed")], arts, seen, feedUrls) == 0,
        "a link already known is not added twice"
  let ackDeadline = getMonoTime() + initDuration(seconds = 10)
  while ackedShared < 2 and getMonoTime() < ackDeadline: sleep(20)
  check ackedShared == 2, "the delivery was acknowledged to the external daemon"
  stopLink()

removeDir(dir)
if failures == 0: echo "test_remote: all ok"
quit(if failures == 0: 0 else: 1)
