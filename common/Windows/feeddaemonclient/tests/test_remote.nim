## The external-daemon path of the AutoBackend with a scripted transport instead of a network: register, article pull
## (`articles` after the cursor, then `ack`), a bad token, and the fall back to the built-in fetching when the server is gone.
import std/[json, strutils]
import ../src/[feedbackend, daemonclient]

var
  failures = 0
  serverUp = true
  acked: int64
  calls: seq[string]

template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

proc fakeServer(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  {.cast(gcsafe).}:
    if not serverUp: return unreachable()
    if token != "good": return %*{"ok": false, "error": "invalid or missing token"}
    let action = req{"action"}.getStr()
    calls.add action
    case action
    of "ping": %*{"ok": true}
    of "register": %*{"ok": true, "acked_up_to": 0, "delivered_up_to": 0}
    of "list_feeds": %*{"ok": true, "feeds": [{"url": "http://a/feed", "name": "A", "articles": 2}]}
    of "status": %*{"ok": true, "apps": [{"app_id": "t", "feeds": 1, "delivered_up_to": 2, "acked_up_to": acked, "unacked": 2 - acked}]}
    of "articles":
      if req{"after_id"}.getBiggestInt() >= 2: %*{"ok": true, "articles": [], "last_id": 2, "more": false}
      else: %*{"ok": true, "last_id": 2, "more": false, "articles": [
        {"id": 1, "url": "http://a/1", "feed_url": "http://a/feed", "feed_title": "A", "title": "One", "guid": "1",
         "summary": "s", "content": "", "image_url": "", "published_at": 1000},
        {"id": 2, "url": "http://a/2", "feed_url": "http://a/feed", "feed_title": "A", "title": "Two", "guid": "2",
         "summary": "", "content": "", "image_url": "", "published_at": 2000}]}
    of "ack":
      acked = req{"up_to_id"}.getBiggestInt()
      %*{"ok": true, "acked_up_to": acked, "delivered_up_to": 2}
    else: %*{"ok": true}

proc newBackend(token: string): AutoBackend =
  var cfg = AutoConfig(appId: "t", workDir: ".", intervalMinutes: 10, setting: dsRemote,
                       remoteUrl: "http://x", remoteToken: token, remoteCall: fakeServer)
  cfg.loadFeeds = proc (): seq[FeedEntry] = @[]
  cfg.saveFeeds = proc (list: seq[FeedEntry]) = discard
  var builtinOn = false
  var hooks: BuiltinHooks
  hooks.begin = proc () = builtinOn = true
  result = newAutoBackend(cfg, hooks)
  result.statusEveryMs = 0
  result.pingEveryMs = 0

block bad_token:
  let backend = newBackend("wrong")
  backend.start()
  check backend.mode == fmBuiltin, "a rejected token must not switch to daemon mode"
  check "token" in backend.statusText, "the status names the reason: " & backend.statusText

block pull_and_ack:
  let backend = newBackend("good")
  backend.start()
  check backend.mode == fmDaemon, "remote daemon engaged"
  check backend.statusText.startsWith("External feed daemon active"), "status text: " & backend.statusText
  let polled = backend.pollForNew()
  check polled.newData and polled.upTo == 2, "articles pulled up to id 2"
  let rows = backend.takeRemoteArticles()
  check rows.len == 2 and rows[0].title == "One" and rows[1].rowid == 2 and rows[1].publishedAt == 2000,
        "both articles arrive with their fields"
  check backend.takeRemoteArticles().len == 0, "taken once"
  backend.acknowledge(polled.upTo)
  check acked == 2, "ack reached the server"
  check not backend.pollForNew().newData, "nothing new after the cursor"

block server_gone:
  let backend = newBackend("good")
  backend.start()
  check backend.mode == fmDaemon, "engaged before the outage"
  serverUp = false
  for _ in 1 .. 3: discard backend.pollForNew()
  check backend.mode == fmBuiltin, "falls back to built-in fetching when the server is gone"
  serverUp = true

block refresh_reconnects:
  let backend = newBackend("good")
  backend.pingEveryMs = 3_600_000            # the timed retry must not be what reconnects here
  serverUp = false
  backend.start()
  check backend.mode == fmBuiltin, "server down at start: built-in fetching"
  serverUp = true
  discard backend.pollForNew()
  check backend.mode == fmBuiltin, "no retry before the ping interval"
  backend.refreshNow()
  discard backend.pollForNew()
  check backend.mode == fmDaemon, "a manual refresh looks for the daemon right away"

if failures == 0: echo "all ok" else: quit(1)
