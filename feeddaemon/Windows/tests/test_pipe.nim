## End-to-end: runs feeddaemon.exe in console mode (own pipe name + data dir), serves feeds from
## 127.0.0.1 and drives the daemon over the named pipe. Run from the project directory after building.
##   A  register / deliver / ack / subscribe / unsubscribe / refresh
##   B  restart without registering: the daemon keeps fetching, delivery waits for the app
##   C  restart with articles nobody acked: retention_days removes them
import std/[json, os, times, tables, strutils, sequtils]
import winim/lean
import winim/inc/shellapi
import sqlite
import testserver

proc call(pipe: string, req: JsonNode): JsonNode =
  var reply = newString(256 * 1024)
  var bytesRead: DWORD
  let requestText = $req
  for attempt in 0 ..< 50:
    if CallNamedPipeW(pipe, unsafeAddr requestText[0], DWORD(requestText.len), addr reply[0], DWORD(reply.len), addr bytesRead, 5000) != 0:
      reply.setLen(bytesRead)
      return parseJson(reply)
    sleep(100)
  raise newException(IOError, "pipe call failed, error " & $GetLastError())

proc scalar(dbPath, sql: string): int =
  ## First column of the first row; -1 if the file or table does not exist yet.
  if not fileExists(dbPath): return -1
  try:
    let db = openDb(dbPath)
    defer: close(db)
    let statement = db.prepare(sql)
    defer: finalize(statement)
    if statement.step(): int(statement.colInt(0)) else: 0
  except CatchableError: -1

proc edit(dbPath, sql: string) =
  let db = openDb(dbPath)
  db.exec(sql)
  close(db)

proc waitFor(what: string, cond: proc(): bool): bool =
  for i in 0 ..< 150:
    if cond(): return true
    sleep(100)
  echo "TIMEOUT waiting for ", what
  false

var failures = 0
template check(cond: bool, msg: string) =
  if not (cond):
    echo "FAIL: ", msg
    inc failures

proc freshRss(tag: string): string =
  ## Two items dated "now" (feedcore drops anything older than the app's maxAgeDays).
  let stamp = now().utc.format("ddd, dd MMM yyyy HH:mm:ss") & " GMT"
  """<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><link>http://x.example/</link><description>d</description>""" &
  "<item><title>First " & tag & "</title><link>http://x.example/" & tag & "/1</link><guid>" & tag & "1</guid><pubDate>" & stamp & "</pubDate><author>jane@example.org (Jane Doe)</author><description>One</description></item>" &
  "<item><title>Second " & tag & "</title><link>http://x.example/" & tag & "/2</link><guid>" & tag & "2</guid><pubDate>" & stamp & "</pubDate><description>Two</description></item>" &
  "</channel></rss>"

var routes = defaultRoutes()
routes["/ok.rss"] = Route(status: 200, body: freshRss("a"), contentType: "application/rss+xml")
routes["/b.rss"] = Route(status: 200, body: freshRss("b"), contentType: "application/rss+xml")
let port = startServer(routes)
let urlA = "http://127.0.0.1:" & $port & "/ok.rss"
let urlB = "http://127.0.0.1:" & $port & "/b.rss"

let root = getTempDir() / "feeddaemon_test_" & $getCurrentProcessId()
removeDir(root)
let dataDir = root / "data"
createDir(dataDir)
const PrivateOk = $ %*{"allow_private_hosts": true}   # the test feeds are served from 127.0.0.1
writeFile(dataDir / "config.json", PrivateOk)
let pipe = r"\\.\pipe\FeedDaemonTest" & $getCurrentProcessId()
let storeDb = dataDir / "store.db"

proc appDir(name: string, withFeeds: bool): string =
  result = root / name
  createDir(result)
  if withFeeds: writeFile(result / "feeds.json", $ %*{"feeds": [{"url": urlA, "name": "T", "enabled": true}]})

let echoDir = appDir("echochamber", true)
let newsDir = appDir("newsboard", true)
let feedmatrixDir = appDir("feedmatrix", false)

putEnv("FEEDDAEMON_PIPE", pipe)
putEnv("FEEDDAEMON_DATA", dataDir)
let exe = getCurrentDir() / "feeddaemon.exe"

proc startDaemon(): PROCESS_INFORMATION =
  var startupInfo = STARTUPINFOW(cb: DWORD(sizeof(STARTUPINFOW)))
  var commandLine = newWideCString("\"" & exe & "\" run")
  doAssert CreateProcessW(nil, cast[LPWSTR](addr commandLine[0]), nil, nil, FALSE, CREATE_NEW_PROCESS_GROUP, nil, nil,
                          addr startupInfo, addr result) != 0, "cannot start feeddaemon.exe"

proc stopDaemon(processInfo: PROCESS_INFORMATION) =
  # graceful stop: CTRL_BREAK reaches the console handler, which sets the stop event
  discard GenerateConsoleCtrlEvent(CTRL_BREAK_EVENT, processInfo.dwProcessId)
  if WaitForSingleObject(processInfo.hProcess, 15000) != WAIT_OBJECT_0:
    echo "FAIL: daemon did not stop within 15 s"
    inc failures
    discard TerminateProcess(processInfo.hProcess, 1)

proc reg(id, dir: string, withFeeds: bool): JsonNode =
  var req = %*{"action": "register", "app_id": id, "work_dir": dir, "interval_minutes": 15}
  if withFeeds: req["feeds_file"] = %(dir / "feeds.json")
  call(pipe, req)

proc app(id: string): JsonNode =
  for appStatus in call(pipe, %*{"action": "status"})["apps"]:
    if appStatus["app_id"].getStr() == id: return appStatus
  newJNull()

let storeRows = "SELECT COUNT(*) FROM articles"

# ======================= A =======================
var daemon = startDaemon()
try:
  check call(pipe, %*{"action": "ping"}){"ok"}.getBool(), "ping"
  check not call(pipe, %*{"action": "bogus", "app_id": "x"}){"ok"}.getBool(), "unknown action is rejected"
  check not reg("Bad Id", echoDir, true){"ok"}.getBool(), "bad app_id is rejected"
  check not call(pipe, %*{"action": "register", "app_id": "x", "work_dir": r"\\evil\share"}){"ok"}.getBool(), "UNC path is rejected"
  check not call(pipe, %*{"action": "register", "app_id": "x", "work_dir": echoDir / "nope"}){"ok"}.getBool(), "missing work_dir is rejected"
  check not call(pipe, %*{"action": "subscribe", "app_id": "nobody", "url": urlA}){"ok"}.getBool(), "subscribe needs register"

  for (id, dir) in [("echochamber", echoDir), ("newsboard", newsDir)]:
    let registration = reg(id, dir, true)
    check registration{"ok"}.getBool() and registration{"feeds"}.getInt() == 1, "register " & id & ": " & $registration

  check waitFor("both apps to get the articles", proc(): bool =
    scalar(echoDir / "matrix.db", "SELECT COUNT(*) FROM articles") == 2 and
    scalar(newsDir / "feeds.db", "SELECT COUNT(*) FROM articles") == 2), "delivery"
  check hits("/ok.rss") == 1, "one fetch serves both apps (hits " & $hits("/ok.rss") & ")"
  check scalar(newsDir / "feeds.db", "SELECT COUNT(*) FROM articles WHERE author='jane@example.org (Jane Doe)'") == 1,
        "the byline reaches the app database"
  check scalar(storeDb, storeRows) == 2, "store holds the 2 articles"
  check fileExists(dataDir / "registry.json"), "registry.json written on register"

  # --- ack only moves the cursor: the articles stay in the store until retention_days
  var delivered = app("echochamber")["delivered_up_to"].getBiggestInt()
  check delivered > 0 and app("echochamber")["unacked"].getInt() == 2, "status shows delivered_up_to / unacked"
  let clampedAck = call(pipe, %*{"action": "ack", "app_id": "newsboard", "up_to_id": delivered + 1000})
  check clampedAck["acked_up_to"].getBiggestInt() == delivered, "ack is clamped to what was delivered"
  check call(pipe, %*{"action": "ack", "app_id": "newsboard", "up_to_id": 0})["acked_up_to"].getBiggestInt() == delivered,
        "ack never goes backwards"
  discard call(pipe, %*{"action": "ack", "app_id": "echochamber", "up_to_id": delivered})
  check scalar(storeDb, storeRows) == 2, "even when every subscriber acked, the articles stay in the store"

  # --- refresh right after a fetch does not ask the feed again (at most once per 60 s) and stores nothing twice
  check call(pipe, %*{"action": "refresh", "app_id": "newsboard"}){"ok"}.getBool(), "refresh"

  # --- log: the daemon's own lines, then only the newer ones
  let logAll = call(pipe, %*{"action": "log", "app_id": "newsboard", "since": 0})
  check logAll{"ok"}.getBool() and logAll{"lines"}.len > 0, "log returns the daemon's lines"
  check logAll{"lines"}.getElems().anyIt(("feed " & urlA & ": ok, 2 new") in it.getStr()), "log has a line per fetched feed"
  let logNext = call(pipe, %*{"action": "log", "app_id": "newsboard", "since": logAll{"last"}.getBiggestInt()})
  check logNext{"ok"}.getBool() and logNext{"lines"}.len < logAll{"lines"}.len, "log with since returns only newer lines"
  sleep(800)
  check hits("/ok.rss") == 1, "refresh within 60 s of the last fetch does not ask the feed again (hits " & $hits("/ok.rss") & ")"
  check scalar(storeDb, storeRows) == 2, "already-seen articles are not stored again"
  check scalar(newsDir / "feeds.db", "SELECT COUNT(*) FROM articles") == 2, "no duplicates in the app database"

  # --- API v1 (feeddaemon/API.md): version, capabilities, error codes
  let pong = call(pipe, %*{"action": "ping"})
  check pong{"api"}.getInt() == 1 and pong{"platform"}.getStr() == "windows" and "articles" in $pong{"capabilities"}, "ping: " & $pong
  check call(pipe, %*{"action": "bogus"}){"code"}.getStr() == "unknown_action", "unknown action code"
  check call(pipe, %*{"action": "list_feeds", "app_id": "nobody"}){"code"}.getStr() == "not_found", "unknown app code"

  # --- a pull app: no work_dir, no feeds.db; it takes the articles with `articles` like on Linux
  let pullReg = call(pipe, %*{"action": "register", "app_id": "puller", "notify": true})
  check pullReg{"ok"}.getBool(), "register without work_dir: " & $pullReg
  check call(pipe, %*{"action": "set_feeds", "app_id": "puller", "feeds": [urlA]}){"added"}.getInt() == 1, "puller subscribes"
  let pulled = call(pipe, %*{"action": "articles", "app_id": "puller"})
  check pulled{"articles"}.len == 2 and not pulled{"more"}.getBool(), "articles returns what the store holds: " & $pulled
  let pulledLast = pulled{"last_id"}.getBiggestInt()
  check app("puller")["delivered_up_to"].getBiggestInt() == pulledLast, "articles moves delivered for a pull app"
  check call(pipe, %*{"action": "ack", "app_id": "puller", "up_to_id": pulledLast}){"acked_up_to"}.getBiggestInt() == pulledLast, "ack"
  check call(pipe, %*{"action": "articles", "app_id": "puller"}){"articles"}.len == 0, "nothing new after the ack"
  let firstOne = call(pipe, %*{"action": "articles", "app_id": "puller", "after_id": 0, "limit": 1})
  check firstOne{"articles"}.len == 1 and firstOne{"more"}.getBool(), "after_id + limit page through"
  check call(pipe, %*{"action": "articles", "app_id": "newsboard", "after_id": 0}){"articles"}.len == 2, "a file-sink app may pull too"
  let checked = call(pipe, %*{"action": "check_feed", "app_id": "puller", "url": urlA})
  check checked{"report"}{"reached"}.getBool() and checked{"report"}{"status"}.getInt() == 200, "check_feed: " & $checked
  check call(pipe, %*{"action": "check_feed", "app_id": "puller", "url": urlB}){"code"}.getStr() == "not_found",
        "check_feed refuses a feed the app has not subscribed to"
  check call(pipe, %*{"action": "unregister", "app_id": "puller"}){"ok"}.getBool(), "unregister the pull app"

  # --- feed management at run time
  check reg("feedmatrix", feedmatrixDir, false){"feeds"}.getInt() == 0, "register without feeds_file"
  check not call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": "ftp://x/y"}){"ok"}.getBool(), "non-http url rejected"
  writeFile(dataDir / "config.json", "{}")
  check not call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": urlB}){"ok"}.getBool(), "a loopback feed is refused by default"
  check not call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": "http://192.168.1.5/rss"}){"ok"}.getBool(), "so is a private address"
  check not call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": "http://[::1]:8080/rss"}){"ok"}.getBool(), "and IPv6 loopback"
  writeFile(dataDir / "config.json", PrivateOk)
  check call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": urlB, "name": "B"}){"new"}.getBool(), "subscribe"
  check waitFor("feed B delivered", proc(): bool = scalar(feedmatrixDir / "feeds.db", "SELECT COUNT(*) FROM articles") == 2),
        "subscribing fetches and delivers"
  check call(pipe, %*{"action": "list_feeds", "app_id": "feedmatrix"})["feeds"].len == 1, "list_feeds"
  let setFeedsReply = call(pipe, %*{"action": "set_feeds", "app_id": "feedmatrix", "feeds": [urlA, {"url": urlB, "name": "B2"}]})
  check setFeedsReply{"added"}.getInt() == 1 and setFeedsReply{"removed"}.getInt() == 0, "set_feeds diff: " & $setFeedsReply
  check call(pipe, %*{"action": "unsubscribe", "app_id": "feedmatrix", "url": urlB}){"removed"}.getBool(), "unsubscribe"
  let feedBHits = hits("/b.rss")
  discard call(pipe, %*{"action": "refresh", "app_id": "feedmatrix"})
  sleep(1500)
  check hits("/b.rss") == feedBHits, "an unsubscribed feed is no longer fetched"
  check call(pipe, %*{"action": "list_feeds", "app_id": "feedmatrix"})["feeds"].len == 1, "list_feeds after unsubscribe"
  for feed in call(pipe, %*{"action": "list_feeds", "app_id": "feedmatrix"})["feeds"]:
    if feed.hasKey("http_status"): check feed{"check_interval_seconds"}.getInt() >= 60, "a fetched feed reports its current check interval: " & $feed

  # --- without interval_minutes the daemon decides: a new app gets 15, a registered one keeps its own
  check call(pipe, %*{"action": "register", "app_id": "feedmatrix", "work_dir": feedmatrixDir, "interval_minutes": 40}){"interval_minutes"}.getInt() == 40,
        "an explicit interval is taken"
  check call(pipe, %*{"action": "register", "app_id": "feedmatrix", "work_dir": feedmatrixDir}){"interval_minutes"}.getInt() == 40,
        "register without interval keeps the app's interval"
  check call(pipe, %*{"action": "register", "app_id": "feedmatrix", "work_dir": feedmatrixDir, "max_interval_minutes": 360}){"max_interval_minutes"}.getInt() == 360,
        "an explicit maximum backoff interval is taken"
  check not call(pipe, %*{"action": "register", "app_id": "feedmatrix", "work_dir": feedmatrixDir, "max_interval_minutes": 99999}){"ok"}.getBool(),
        "a maximum above 7 days is refused"
  check call(pipe, %*{"action": "subscribe", "app_id": "feedmatrix", "url": urlA}){"ok"}.getBool(), "subscribe without interval"
  for feed in call(pipe, %*{"action": "list_feeds", "app_id": "feedmatrix"})["feeds"]:
    check feed["max_interval_minutes"].getInt() == 360, "a feed without its own maximum follows the app's: " & $feed
  for feed in call(pipe, %*{"action": "list_feeds", "app_id": "feedmatrix"})["feeds"]:
    check feed["interval_minutes"].getInt() == 40, "a feed without its own interval follows the app's: " & $feed

  # feedmatrix holds the articles of B
  delivered = app("feedmatrix")["delivered_up_to"].getBiggestInt()
  discard call(pipe, %*{"action": "ack", "app_id": "feedmatrix", "up_to_id": delivered})
  # feed B has no subscriber left: its 2 articles are kept for a grace period (a re-subscribing app still gets them)
  check scalar(storeDb, storeRows) == 4 and scalar(storeDb, "SELECT COUNT(*) FROM articles WHERE feed_url LIKE '%/ok.rss'") == 2,
        "acks delete nothing: the articles of both feeds remain in the store"

  check call(pipe, %*{"action": "unregister", "app_id": "newsboard"}){"ok"}.getBool(), "unregister"
  check not call(pipe, %*{"action": "unregister", "app_id": "newsboard"}){"ok"}.getBool(), "second unregister fails"

  # --- get_config / set_config (retention_days)
  check call(pipe, %*{"action": "get_config"}){"retention_days"}.getInt() == 30, "default retention is 30 days"
  writeFile(dataDir / "config.json", $ %*{"retention_days": 30, "other": "keep", "allow_private_hosts": true})
  let elevated = IsUserAnAdmin() != 0
  if not elevated:
    # a normal user may read the config but not change it (it is global and prunes everybody's articles)
    check not call(pipe, %*{"action": "set_config", "retention_days": 1}){"ok"}.getBool(), "set_config refused without elevation"
    check call(pipe, %*{"action": "get_config"}){"retention_days"}.getInt() == 30, "a refused set_config changes nothing"
  else:   # run this test from an elevated prompt to cover the accepted path
    check call(pipe, %*{"action": "set_config", "retention_days": 5}){"retention_days"}.getInt() == 5, "set_config"
    check call(pipe, %*{"action": "get_config"}){"retention_days"}.getInt() == 5, "get_config returns the new value"
    let configJson = parseJson(readFile(dataDir / "config.json"))
    check configJson{"retention_days"}.getInt() == 5 and configJson{"other"}.getStr() == "keep", "config.json updated, other keys kept"
    for bad in [%(-1), %3651, %"x", newJNull()]:
      check not call(pipe, %*{"action": "set_config", "retention_days": bad}){"ok"}.getBool(), "set_config rejects " & $bad
    check call(pipe, %*{"action": "get_config"}){"retention_days"}.getInt() == 5, "rejected values change nothing"

  # --- push: register with notify:true returns an event that is signalled after a delivery
  check not reg("feedmatrix", feedmatrixDir, false).hasKey("notify_event"), "no notify_event unless asked (old clients unchanged)"
  let pushDir = appDir("pusher", false)
  let pusherReply = call(pipe, %*{"action": "register", "app_id": "pusher", "work_dir": pushDir, "interval_minutes": 15, "notify": true})
  check pusherReply{"ok"}.getBool() and pusherReply.hasKey("notify_event"), "register with notify returns notify_event: " & $pusherReply
  let notifyEventName = pusherReply{"notify_event"}.getStr()
  let notifyEvent = OpenEventW(SYNCHRONIZE, FALSE, notifyEventName)
  check notifyEvent != 0, "client can open the event, error " & $GetLastError()
  check OpenEventW(EVENT_MODIFY_STATE, FALSE, notifyEventName) == 0, "client cannot get set/reset rights on the event"
  discard WaitForSingleObject(notifyEvent, 1500)              # drain a signal from the initial (empty) delivery, if any
  check WaitForSingleObject(notifyEvent, 300) == WAIT_TIMEOUT, "no signal while nothing is delivered"
  check call(pipe, %*{"action": "subscribe", "app_id": "pusher", "url": urlB, "name": "B"}){"ok"}.getBool(), "pusher subscribes"
  check WaitForSingleObject(notifyEvent, 8000) == WAIT_OBJECT_0, "event is signalled after the delivery"
  check scalar(pushDir / "feeds.db", "SELECT COUNT(*) FROM articles") == 2, "the articles are in the db when the event fires"
  let reRegister = call(pipe, %*{"action": "register", "app_id": "pusher", "work_dir": pushDir, "interval_minutes": 15, "notify": true})
  check reRegister{"notify_event"}.getStr() == notifyEventName, "re-register keeps the notify event: " & $reRegister
  discard WaitForSingleObject(notifyEvent, 300)
  check call(pipe, %*{"action": "subscribe", "app_id": "pusher", "url": urlA, "name": "A"}){"ok"}.getBool(), "pusher subscribes to A"
  check WaitForSingleObject(notifyEvent, 8000) == WAIT_OBJECT_0, "the kept event is still signalled after a delivery"
  discard CloseHandle(notifyEvent)
  check call(pipe, %*{"action": "unregister", "app_id": "pusher"}){"ok"}.getBool(), "unregister pusher"
finally:
  stopDaemon(daemon)

# ======================= B: restart, nobody registers =======================
edit(echoDir / "matrix.db", "DELETE FROM articles")               # the app lost its articles ...
edit(storeDb, "DELETE FROM articles; DELETE FROM seen; UPDATE feeds SET last_fetch=1")   # ... and so did the store; the feeds are due again
edit(storeDb, "UPDATE feeds SET orphan_since=1 WHERE orphan_since>0") # ... and the grace period of feed B is over
removeFile(dataDir / "feedstate.json")                             # (as if the feed backoff had elapsed)
let hitsBefore = hits("/ok.rss")
daemon = startDaemon()
try:
  check waitFor("fetch without any registration", proc(): bool =
    hits("/ok.rss") > hitsBefore and scalar(storeDb, storeRows) == 2), "the daemon fetches the remembered feeds on its own"
  check scalar(storeDb, "SELECT COUNT(*) FROM articles WHERE feed_url LIKE '%/b.rss'") == 0,
        "articles of a feed nobody subscribes to are dropped after the grace period"
  sleep(500)
  check scalar(echoDir / "matrix.db", "SELECT COUNT(*) FROM articles") == 0, "no delivery before the app registers"
  check not app("echochamber"){"authorized"}.getBool(), "restored app waits for re-registration"
  check reg("echochamber", echoDir, false){"feeds"}.getInt() == 1, "subscriptions survived the restart"
  check waitFor("backlog delivered after register", proc(): bool =
    scalar(echoDir / "matrix.db", "SELECT COUNT(*) FROM articles") == 2), "backlog delivered on re-register"
finally:
  stopDaemon(daemon)

# ======================= C: articles older than retention_days are dropped =======================
writeFile(dataDir / "config.json", $ %*{"retention_days": 1, "allow_private_hosts": true})
edit(storeDb, "UPDATE articles SET fetched_at=1")
let sizeBefore = getFileSize(storeDb)
daemon = startDaemon()
try:
  check waitFor("retention", proc(): bool = scalar(storeDb, storeRows) == 0), "retention_days removes old articles"
finally:
  stopDaemon(daemon)
check getFileSize(storeDb) <= sizeBefore, "store.db did not grow"

let registryJson = parseJson(readFile(dataDir / "registry.json"))
check registryJson["apps"].len == 2, "registry.json holds the two remaining apps"
removeDir(root)
stopServer()
if failures == 0: echo "ALL OK" else: quit(1)
