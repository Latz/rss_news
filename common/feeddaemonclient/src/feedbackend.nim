## FeedBackend: the one interface a program talks to for "where do my articles come from".
##   DaemonBackend  every call is a daemon action (pipe / Unix socket / HTTP); fetches and parses nothing itself
##   BuiltinBackend the program's own feedcore fetching, attached through hooks (code stays in the program)
##   AutoBackend    owns both, picks one at start, watches for the daemon appearing / vanishing and switches
## The program only holds an AutoBackend (as FeedBackend) and never asks which mode is active, except to decide
## where articles come from: in daemon mode it reads them from its DB and acknowledges them, in builtin mode its
## own fetch cycle writes them. Everything here runs on the program's background thread, never on the UI thread
## (daemon calls block for up to 2 s).
import std/[json, times, monotimes, sequtils]
import ./feedpush
when defined(windows): import winim/lean
else:
  type HANDLE = int   # Linux: wakeHandle is the push connection's file descriptor
import ./[daemonclient, feedsdb]

type
  FeedMode* = enum fmBuiltin, fmDaemon
  DaemonSetting* = enum dsAuto, dsNever, dsRemote
    ## "Use the feed daemon": automatic (local pipe) / never / an external daemon over HTTP (Linux feeddaemon)

  RemoteCall* = proc (url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.}
    ## The program's HTTP transport (POST <url>/rpc with a bearer token) so this library needs no HTTP stack.
    ## Must answer like daemonCall: a transport failure is {"ok":false,"error":NotReachable}.

  FeedEntry* = object
    url*, name*: string
    enabled*: bool

  FeedInfo* = object
    ## One row of the feed dialog; the status fields are only filled in daemon mode.
    url*, name*, lastFetch*: string
    articles*, httpStatus*, consecutiveErrors*: int
    intervalSec*: int        ## the gap to the next check as the daemon scheduled it, backoff included; 0 = unknown
    disabled*, hasState*: bool

  DaemonStatus* = object
    known*, authorized*: bool
    lastRun*, lastStatus*: string
    lastNew*, feeds*: int
    delivered*, acked*, unacked*: int64

  PollResult* = object
    newData*: bool          ## daemon mode: new articles are in the DB, read them, then acknowledge(upTo)
    upTo*: int64
    modeChanged*: bool      ## the active mode switched since the last poll: refresh the display and the data

  LogReply* = object
    lines*: seq[string]
    last*: int64        ## number of the newest line; ask for the next ones with since = last
    error*: string      ## "" = ok; an older daemon answers "unknown action"

  FeedBackend* = ref object of RootObj

method start*(backend: FeedBackend) {.base.} =
  discard backend
method addFeed*(backend: FeedBackend, url, name: string) {.base.} =
  discard backend; discard url; discard name
method removeFeed*(backend: FeedBackend, url: string) {.base.} =
  discard backend; discard url
method setFeeds*(backend: FeedBackend, list: seq[FeedEntry]) {.base.} =
  discard backend; discard list
method listFeeds*(backend: FeedBackend): seq[FeedInfo] {.base.} =
  discard backend
method refreshNow*(backend: FeedBackend) {.base.} =
  discard backend
method logLines*(backend: FeedBackend, since: int64): LogReply {.base.} =
  discard backend; discard since
  LogReply(error: "no daemon in use")
method pollForNew*(backend: FeedBackend): PollResult {.base.} =
  discard backend
method acknowledge*(backend: FeedBackend, upTo: int64) {.base.} =
  discard backend; discard upTo
method shutdown*(backend: FeedBackend) {.base.} =
  discard backend
method mode*(backend: FeedBackend): FeedMode {.base.} =
  discard backend
  fmBuiltin
method statusText*(backend: FeedBackend): string {.base.} =
  discard backend
  ""
method takeNotice*(backend: FeedBackend): string {.base.} =
  discard backend
  ""
method waitMs*(backend: FeedBackend): int {.base.} =
  discard backend
  3_600_000   ## how long the owner may sleep before the next pollForNew
method pollSoon*(backend: FeedBackend) {.base.} =
  discard backend   ## makes the next pollForNew ask right away (after a wakeHandle signal)
method wakeHandle*(backend: FeedBackend): HANDLE {.base.} =
  discard backend
  result = 0
  ## Push: what the owner waits on next to its own events (0 = none, only the timed poll). Windows: an event the
  ## daemon signals after a delivery. Linux: the push connection's fd (watch / SSE), readable on an event or a
  ## heartbeat. On a signal the owner calls pollSoon, which asks the daemon right away if it was an event;
  ## the timed poll stays as the safety net.

proc nowMs(): int64 = getMonoTime().ticks div 1_000_000

# -- Builtin -------------------------------------------------------------------------

type
  BuiltinHooks* = object
    ## The program's own fetch cycle, unchanged, behind four hooks (any may stay nil).
    begin*: proc() {.closure.}                    ## start the periodic own fetching
    stop*: proc() {.closure.}                     ## start no further cycles (an in-flight one may finish)
    applyFeeds*: proc(list: seq[FeedEntry]) {.closure.}
    refresh*: proc() {.closure.}

  BuiltinBackend* = ref object of FeedBackend
    hooks: BuiltinHooks
    feeds: seq[FeedEntry]

proc newBuiltinBackend*(hooks: BuiltinHooks): BuiltinBackend = BuiltinBackend(hooks: hooks)

proc apply(backend: BuiltinBackend) =
  if backend.hooks.applyFeeds != nil: backend.hooks.applyFeeds(backend.feeds)

method start*(backend: BuiltinBackend) =
  if backend.hooks.begin != nil: backend.hooks.begin()
method addFeed*(backend: BuiltinBackend, url, name: string) =
  for feed in backend.feeds.mitems:
    if feed.url == url:
      feed.enabled = true
      if name.len > 0: feed.name = name
      backend.apply(); return
  backend.feeds.add FeedEntry(url: url, name: name, enabled: true)
  backend.apply()
method removeFeed*(backend: BuiltinBackend, url: string) =
  var kept: seq[FeedEntry]
  for feed in backend.feeds:
    if feed.url != url: kept.add feed
  backend.feeds = kept
  backend.apply()
method setFeeds*(backend: BuiltinBackend, list: seq[FeedEntry]) =
  backend.feeds = list
  backend.apply()
method listFeeds*(backend: BuiltinBackend): seq[FeedInfo] =
  for feed in backend.feeds: result.add FeedInfo(url: feed.url, name: feed.name, disabled: not feed.enabled)
method refreshNow*(backend: BuiltinBackend) =
  if backend.hooks.refresh != nil: backend.hooks.refresh()
method acknowledge*(backend: BuiltinBackend, upTo: int64) =
  discard backend; discard upTo   # nothing to acknowledge: it wrote the articles itself
method shutdown*(backend: BuiltinBackend) =
  if backend.hooks.stop != nil: backend.hooks.stop()

# -- Daemon --------------------------------------------------------------------------

type
  DaemonBackend* = ref object of FeedBackend
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    maxIntervalMinutes*: int         ## longest gap the daemon may back a quiet feed off to; 0 = the daemon's default (1 day)
    failStreak*: int                 ## consecutive calls that ended in "daemon not reachable"
    status*: DaemonStatus
    feedInfo*: seq[FeedInfo]
    lastSeen: int64                  ## highest delivered_up_to already reported by pollForNew
    remoteUrl, remoteToken: string   ## external daemon (remoteCall != nil): HTTP instead of the pipe
    remoteInsecure: bool             ## accept an untrusted / mismatching TLS certificate
    remoteCall: RemoteCall
    inbox: seq[DbArticle]            ## remote mode: pulled articles waiting for the program (takeRemoteArticles)
    notifyHandle: HANDLE             ## the daemon's delivery event (SYNCHRONIZE only), 0 = older daemon / not available
    push: PushLink                   ## open watch / SSE connection (feedpush; Windows: only to an external daemon)

proc newDaemonBackend*(appId, workDir: string, intervalMinutes, maxAgeDays: int, maxIntervalMinutes = 0): DaemonBackend =
  DaemonBackend(appId: appId, workDir: workDir, intervalMinutes: intervalMinutes, maxAgeDays: maxAgeDays,
                maxIntervalMinutes: maxIntervalMinutes)

proc isRemote*(backend: DaemonBackend): bool = backend.remoteCall != nil

proc call(backend: DaemonBackend, req: JsonNode): JsonNode =
  if not req.hasKey("app_id") and req{"action"}.getStr() != "ping": req["app_id"] = %backend.appId
  result = if backend.isRemote: backend.remoteCall(backend.remoteUrl, backend.remoteToken, backend.remoteInsecure, req) else: daemonCall(req)
  if not result.isOk and result.errorText == NotReachable: inc backend.failStreak
  else: backend.failStreak = 0

proc closeNotify(backend: DaemonBackend) =
  when defined(windows):
    if backend.notifyHandle != 0:
      discard CloseHandle(backend.notifyHandle)
      backend.notifyHandle = 0
  backend.push.close()

proc ensurePush(backend: DaemonBackend) =
  ## (Re)opens the push connection when it is down and its backoff has passed (Windows: SSE to an external daemon;
  ## the local pipe daemon has its notify event).
  if not backend.push.due: return
  if backend.isRemote: backend.push.connectRemote(backend.remoteUrl, backend.remoteToken, backend.remoteInsecure, backend.lastSeen)
  else:
    when not defined(windows): backend.push.connectLocal(backend.appId, backend.lastSeen)

proc pushActive*(backend: DaemonBackend): bool =
  ## The push connection is open, so the timed poll is only a safety net.
  backend.push.isConnected

proc drainPush*(backend: DaemonBackend): bool =
  ## After wakeHandle signalled: true if the daemon announced new articles (Windows: both events mean exactly that;
  ## Linux: reads the connection, a heartbeat is not news).
  when defined(windows): true
  else: backend.push.drain()

proc friendlyError(reply: JsonNode): string =
  if reply.errorText == NotReachable: "daemon not found" else: "Daemon: " & reply.errorText

proc enabledSpecs(list: seq[FeedEntry]): JsonNode =
  result = newJArray()
  for feed in list:
    if feed.enabled: result.add %*{"url": feed.url, "name": feed.name}

proc parseFeedInfo(reply: JsonNode): seq[FeedInfo] =
  for feedJson in reply{"feeds"}:
    var info = FeedInfo(url: feedJson{"url"}.getStr(), name: feedJson{"name"}.getStr(), lastFetch: feedJson{"last_fetch"}.getStr(),
                        articles: feedJson{"articles"}.getInt())
    if feedJson.hasKey("http_status"):
      info.hasState = true
      info.httpStatus = feedJson{"http_status"}.getInt()
      info.consecutiveErrors = feedJson{"consecutive_errors"}.getInt()
      info.disabled = feedJson{"disabled"}.getBool()
      info.intervalSec = feedJson{"check_interval_seconds"}.getInt()
    result.add info

proc parseStatus(reply: JsonNode, appId: string): DaemonStatus =
  for appJson in reply{"apps"}:
    if appJson{"app_id"}.getStr() != appId: continue
    return DaemonStatus(known: true, authorized: appJson{"authorized"}.getBool(), lastRun: appJson{"last_run"}.getStr(),
                        lastStatus: appJson{"last_status"}.getStr(), lastNew: appJson{"last_new"}.getInt(),
                        feeds: appJson{"feeds"}.getInt(), delivered: appJson{"delivered_up_to"}.getBiggestInt(),
                        acked: appJson{"acked_up_to"}.getBiggestInt(), unacked: appJson{"unacked"}.getBiggestInt())

proc ping*(backend: DaemonBackend): string =
  ## "" = daemon answered ok, else the reason. (Remote: also proves the token is accepted.)
  let reply = backend.call(%*{"action": "ping"})
  if reply.isOk: "" else: friendlyError(reply)

proc engage*(backend: DaemonBackend, local: seq[FeedEntry]): string =
  ## register, then hand over `local` once if the daemon holds no subscriptions yet. "" = ok, else the reason.
  ## (feeds_file is not used: set_feeds does the same one-time import and works with any list format.)
  var req = %*{"action": "register"}
  if backend.intervalMinutes > 0: req["interval_minutes"] = %backend.intervalMinutes   # 0: the daemon decides
  if backend.maxIntervalMinutes > 0: req["max_interval_minutes"] = %backend.maxIntervalMinutes
  when defined(windows):
    if not backend.isRemote:                         # the pipe daemon writes into work_dir and signals an event; HTTP has neither
      req["work_dir"] = %backend.workDir
      req["notify"] = %true
    if backend.maxAgeDays > 0 and not backend.isRemote: req["max_age_days"] = %backend.maxAgeDays   # 0 = the program has no such setting: the daemon's default
  var reply = backend.call(req)
  if not reply.isOk: return friendlyError(reply)
  backend.lastSeen = reply{"acked_up_to"}.getBiggestInt()
  backend.closeNotify()
  when defined(windows):
    let evName = reply{"notify_event"}.getStr()    # absent on an older daemon: polling only, as before
    if evName.len > 0: backend.notifyHandle = OpenEventW(SYNCHRONIZE, FALSE, evName)
  reply = backend.call(%*{"action": "list_feeds"})
  if not reply.isOk: return friendlyError(reply)
  if reply{"feeds"}.len == 0 and enabledSpecs(local).len > 0:
    let setFeedsReply = backend.call(%*{"action": "set_feeds", "feeds": enabledSpecs(local)})
    if not setFeedsReply.isOk: return friendlyError(setFeedsReply)
    reply = backend.call(%*{"action": "list_feeds"})
    if not reply.isOk: return friendlyError(reply)
  backend.feedInfo = parseFeedInfo(reply)
  backend.status = DaemonStatus()
  ""

proc refreshStatus*(backend: DaemonBackend): bool =
  ## One retry on "not reachable" so a vanished daemon is noticed within one poll.
  var reply = backend.call(%*{"action": "status"})
  if not reply.isOk and reply.errorText == NotReachable: reply = backend.call(%*{"action": "status"})
  if not reply.isOk: return false
  backend.status = parseStatus(reply, backend.appId)
  if backend.isRemote or not defined(windows):
    backend.status.authorized = true   # a token or the socket's permissions already prove who we are; the Linux status has no such field
  elif backend.status.known and not backend.status.authorized and backend.engage(@[]).len == 0:
    # the service restarted and forgot our logon token: register again by ourselves, the subscriptions are kept
    reply = backend.call(%*{"action": "status"})
    if reply.isOk: backend.status = parseStatus(reply, backend.appId)
  true

method start*(backend: DaemonBackend) = discard backend.engage(@[])
method addFeed*(backend: DaemonBackend, url, name: string) =
  var req = %*{"action": "subscribe", "url": url, "name": name}
  if backend.intervalMinutes > 0: req["interval_minutes"] = %backend.intervalMinutes   # 0: the feed follows the daemon's interval
  if backend.maxIntervalMinutes > 0: req["max_interval_minutes"] = %backend.maxIntervalMinutes
  discard backend.call(req)
method removeFeed*(backend: DaemonBackend, url: string) = discard backend.call(%*{"action": "unsubscribe", "url": url})
method setFeeds*(backend: DaemonBackend, list: seq[FeedEntry]) =
  discard backend.call(%*{"action": "set_feeds", "feeds": enabledSpecs(list)})
method listFeeds*(backend: DaemonBackend): seq[FeedInfo] =
  let reply = backend.call(%*{"action": "list_feeds"})
  if reply.isOk: backend.feedInfo = parseFeedInfo(reply)
  backend.feedInfo
method refreshNow*(backend: DaemonBackend) = discard backend.call(%*{"action": "refresh"})
method logLines*(backend: DaemonBackend, since: int64): LogReply =
  let reply = backend.call(%*{"action": "log", "since": since})
  if not reply.isOk: return LogReply(last: since, error: friendlyError(reply))
  LogReply(lines: reply{"lines"}.getElems().mapIt(it.getStr()), last: reply{"last"}.getBiggestInt())
proc pullArticles(backend: DaemonBackend): PollResult =
  ## Pull what is new with `articles` (Linux socket or any HTTP daemon): the articles land in `inbox`, not in a feeds.db.
  for _ in 1 .. 5:                           # `more` = the daemon holds further pages
    let reply = backend.call(%*{"action": "articles", "after_id": backend.lastSeen, "limit": 1000})
    if not reply.isOk: return
    for articleJson in reply{"articles"}:
      backend.inbox.add DbArticle(rowid: articleJson{"id"}.getBiggestInt(), feedUrl: articleJson{"feed_url"}.getStr(),
                                  feedTitle: articleJson{"feed_title"}.getStr(), title: articleJson{"title"}.getStr(), url: articleJson{"url"}.getStr(),
                                  guid: articleJson{"guid"}.getStr(), summary: articleJson{"summary"}.getStr(), content: articleJson{"content"}.getStr(),
                                  imageUrl: articleJson{"image_url"}.getStr(), publishedAt: articleJson{"published_at"}.getBiggestInt(),
                                  author: articleJson{"author"}.getStr(), thumbUrl: articleJson{"thumb_url"}.getStr(),
                                  categories: articleJson{"categories"}.getElems().mapIt(it.getStr()))
    let lastId = reply{"last_id"}.getBiggestInt()
    if lastId > backend.lastSeen:
      backend.lastSeen = lastId
      result = PollResult(newData: true, upTo: lastId)
    if not reply{"more"}.getBool(): break

method pollForNew*(backend: DaemonBackend): PollResult =
  if backend.isRemote or not defined(windows):   # only the local Windows daemon writes a feeds.db
    result = backend.pullArticles()
    discard backend.refreshStatus()                # for the status line
    backend.ensurePush()                           # so the next articles announce themselves
    return
  if not backend.refreshStatus() or not backend.status.known: return
  if backend.status.delivered > backend.lastSeen:
    backend.lastSeen = backend.status.delivered
    result = PollResult(newData: true, upTo: backend.status.delivered)
method acknowledge*(backend: DaemonBackend, upTo: int64) =
  discard backend.call(%*{"action": "ack", "up_to_id": upTo})
  discard backend.refreshStatus()                 # so the display shows the new unacked count
method mode*(backend: DaemonBackend): FeedMode =
  discard backend
  fmDaemon
method wakeHandle*(backend: DaemonBackend): HANDLE =
  when defined(windows): (if backend.isRemote: backend.push.newsEvent else: backend.notifyHandle)
  else: HANDLE(backend.push.fd)

proc formatLastRun*(iso: string): string =
  if iso.len == 0: return "none yet"
  try: parse(iso, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).local.format("yyyy-MM-dd HH:mm")
  except CatchableError: iso

proc daemonText*(status: DaemonStatus, remote = false): string =
  result = if remote: "External feed daemon active" else: "Feed daemon active"
  if remote:
    if status.known: result &= " · " & $status.feeds & " feeds · " & $status.unacked & " unacknowledged"
    return
  if not status.known: return
  if not status.authorized: return result & " · waiting for sign-in"
  result &= " · last fetch " & formatLastRun(status.lastRun) & " · " & $status.feeds & " feeds · " & $status.unacked & " unacknowledged"

proc builtinText*(reason: string): string =
  result = "Built-in fetching"
  if reason.len > 0: result &= " (" & reason & ")"

# -- Auto ----------------------------------------------------------------------------

type
  AutoConfig* = object
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    maxIntervalMinutes*: int               ## 0 = the daemon's default (1 day)
    setting*: DaemonSetting
    remoteUrl*, remoteToken*: string       ## dsRemote: base URL and bearer token of the external daemon
    remoteInsecure*: bool                  ## dsRemote: accept an untrusted TLS certificate
    remoteCall*: RemoteCall                ## dsRemote: the HTTP transport
    loadFeeds*: proc(): seq[FeedEntry] {.closure.}          ## the program's own feed list (the cache)
    saveFeeds*: proc(list: seq[FeedEntry]) {.closure.}

  AutoBackend* = ref object of FeedBackend
    config: AutoConfig
    builtin: BuiltinBackend
    daemon: DaemonBackend
    active: FeedMode
    reason: string
    feeds: seq[FeedEntry]
    nextPing, nextStatus: int64
    followUps: seq[int64]            ## one-off extra status polls after refresh / subscribe
    notice: string
    changed: bool
    pingEveryMs*, statusEveryMs*: int64   ## 5 min / 60 s; tests shorten them

const
  FollowUpDelaysMs = [3_000'i64, 10_000, 30_000]
  PushSafetyPollMs = 600_000'i64   # the status poll while a push connection is open

proc newAutoBackend*(config: AutoConfig, hooks: BuiltinHooks): AutoBackend =
  result = AutoBackend(config: config, builtin: newBuiltinBackend(hooks),
                       daemon: newDaemonBackend(config.appId, config.workDir, config.intervalMinutes, config.maxAgeDays,
                                          config.maxIntervalMinutes),
                       pingEveryMs: 300_000, statusEveryMs: 60_000)
  if config.setting == dsRemote:
    if config.remoteCall == nil or config.remoteUrl.len == 0:
      result.config.setting = dsNever           # nothing to connect to: behave as "daemon off"
    else:
      result.daemon.remoteUrl = config.remoteUrl
      result.daemon.remoteToken = config.remoteToken
      result.daemon.remoteInsecure = config.remoteInsecure
      result.daemon.remoteCall = config.remoteCall

proc saveCache(backend: AutoBackend) =
  if backend.config.saveFeeds != nil: backend.config.saveFeeds(backend.feeds)

proc scheduleFollowUps(backend: AutoBackend) =
  let currentMs = nowMs()
  for delay in FollowUpDelaysMs: backend.followUps.add currentMs + delay

proc nameOf(feeds: seq[FeedEntry], url: string): string =
  for feed in feeds:
    if feed.url == url: result = feed.name

proc mergeDaemonList(backend: AutoBackend) =
  ## The daemon is authoritative for what is subscribed; entries the user disabled stay in the cache.
  var merged: seq[FeedEntry]
  for info in backend.daemon.feedInfo:
    let name = if info.name.len > 0: info.name else: backend.feeds.nameOf(info.url)
    merged.add FeedEntry(url: info.url, name: name, enabled: true)
  for feed in backend.feeds:
    if not feed.enabled and not merged.anyIt(it.url == feed.url): merged.add feed
  backend.feeds = merged
  backend.saveCache()

proc goBuiltin(backend: AutoBackend, why: string, announce: bool) =
  backend.active = fmBuiltin
  backend.daemon.closeNotify()
  backend.reason = why
  backend.builtin.setFeeds(backend.feeds)
  backend.builtin.start()
  backend.nextPing = nowMs() + backend.pingEveryMs
  backend.followUps.setLen(0)
  if announce:
    backend.notice = "Feed daemon no longer reachable – built-in fetching active"
    backend.changed = true

proc tryDaemon(backend: AutoBackend): bool =
  ## ping, then register. On success the mode is daemon; otherwise `reason` says why not.
  let pingError = backend.daemon.ping()
  if pingError.len > 0:
    backend.reason = pingError
    return false
  let engageError = backend.daemon.engage(backend.feeds)
  if engageError.len > 0:
    backend.reason = engageError
    return false
  backend.mergeDaemonList()
  backend.active = fmDaemon
  backend.reason = ""
  backend.nextStatus = 0                 # first status poll right away, then again while the daemon fetches
  backend.scheduleFollowUps()
  true

method start*(backend: AutoBackend) =
  backend.feeds = if backend.config.loadFeeds != nil: backend.config.loadFeeds() else: @[]
  if backend.config.setting == dsNever:
    backend.goBuiltin("daemon switched off", false)
  elif backend.tryDaemon():
    backend.notice = "Feed daemon active"
    backend.changed = true
  else:
    backend.goBuiltin(if backend.reason == "daemon not found": "daemon not found" else: backend.reason, false)
    backend.notice = builtinText(backend.reason)

proc checkFallback(backend: AutoBackend) =
  if backend.active == fmDaemon and backend.daemon.failStreak >= 2:
    backend.daemon.failStreak = 0
    backend.goBuiltin("daemon no longer reachable", true)

method mode*(backend: AutoBackend): FeedMode = backend.active

method statusText*(backend: AutoBackend): string =
  if backend.active == fmDaemon: daemonText(backend.daemon.status, backend.daemon.isRemote) else: builtinText(backend.reason)

method takeNotice*(backend: AutoBackend): string =
  result = backend.notice
  backend.notice = ""

method addFeed*(backend: AutoBackend, url, name: string) =
  var found = false
  for feed in backend.feeds.mitems:
    if feed.url == url:
      feed.enabled = true
      if name.len > 0: feed.name = name
      found = true
  if not found: backend.feeds.add FeedEntry(url: url, name: name, enabled: true)
  backend.saveCache()
  if backend.active == fmDaemon:
    backend.daemon.addFeed(url, name)
    backend.scheduleFollowUps()
    backend.checkFallback()
  else:
    backend.builtin.addFeed(url, name)

method removeFeed*(backend: AutoBackend, url: string) =
  var kept: seq[FeedEntry]
  for feed in backend.feeds:
    if feed.url != url: kept.add feed
  backend.feeds = kept
  backend.saveCache()
  if backend.active == fmDaemon:
    backend.daemon.removeFeed(url)
    backend.checkFallback()
  else:
    backend.builtin.removeFeed(url)

method setFeeds*(backend: AutoBackend, list: seq[FeedEntry]) =
  ## `list` may contain disabled entries: they stay in the cache but are not subscribed anywhere.
  backend.feeds = list
  backend.saveCache()
  if backend.active == fmDaemon:
    backend.daemon.setFeeds(list)
    backend.scheduleFollowUps()
    backend.checkFallback()
  else:
    backend.builtin.setFeeds(list)

method logLines*(backend: AutoBackend, since: int64): LogReply =
  if backend.active == fmDaemon: backend.daemon.logLines(since) else: LogReply(last: since, error: builtinText(backend.reason))

method listFeeds*(backend: AutoBackend): seq[FeedInfo] =
  if backend.active == fmDaemon:
    result = backend.daemon.listFeeds()
    if backend.daemon.failStreak == 0: backend.mergeDaemonList()
    backend.checkFallback()
    if backend.active == fmDaemon:
      for feed in backend.feeds:            # disabled feeds are not subscribed, but the dialog still lists them
        if not feed.enabled: result.add FeedInfo(url: feed.url, name: feed.name, disabled: true)
      return
  result = @[]
  for feed in backend.feeds: result.add FeedInfo(url: feed.url, name: feed.name, disabled: not feed.enabled)

method refreshNow*(backend: AutoBackend) =
  if backend.active == fmDaemon:
    backend.daemon.refreshNow()
    backend.scheduleFollowUps()
    backend.checkFallback()
  else:
    if backend.config.setting != dsNever: backend.nextPing = 0   # a manual refresh looks for the daemon again right away
    backend.builtin.refreshNow()

proc lookForDaemon(backend: AutoBackend, currentMs: int64): PollResult =
  ## With the own fetching active: from time to time, whether a daemon is there now.
  if backend.config.setting == dsNever or currentMs < backend.nextPing: return
  backend.nextPing = currentMs + backend.pingEveryMs
  if not backend.tryDaemon(): return
  backend.builtin.shutdown()          # never both at once: stop the own fetching, the daemon takes over
  backend.notice = "Feed daemon found – switching to the feed daemon"
  backend.changed = true
  result = backend.daemon.pollForNew()

method pollForNew*(backend: AutoBackend): PollResult =
  let currentMs = nowMs()
  case backend.active
  of fmDaemon:
    var due = currentMs >= backend.nextStatus
    while backend.followUps.len > 0 and backend.followUps[0] <= currentMs:
      backend.followUps.delete(0)
      due = true
    if due:
      # with push the status poll is only a safety net
      backend.nextStatus = currentMs + (if backend.daemon.pushActive: max(backend.statusEveryMs, PushSafetyPollMs) else: backend.statusEveryMs)
      result = backend.daemon.pollForNew()
      backend.checkFallback()
  of fmBuiltin:
    result = backend.lookForDaemon(currentMs)
  if backend.changed:
    backend.changed = false
    result.modeChanged = true

proc pollNow*(backend: AutoBackend) =
  ## Makes the next pollForNew ask the daemon / look for it right away.
  backend.nextStatus = 0
  backend.nextPing = 0

method acknowledge*(backend: AutoBackend, upTo: int64) =
  if backend.active == fmDaemon:
    backend.daemon.acknowledge(upTo)
    backend.checkFallback()

method waitMs*(backend: AutoBackend): int =
  let currentMs = nowMs()
  var due = if backend.active == fmDaemon: backend.nextStatus
            elif backend.config.setting != dsNever: backend.nextPing
            else: currentMs + 3_600_000
  if backend.active == fmDaemon:
    for followUpMs in backend.followUps: due = min(due, followUpMs)
  int(max(200'i64, min(due - currentMs, 3_600_000'i64)))

method pollSoon*(backend: AutoBackend) =
  if backend.active != fmDaemon or backend.daemon.drainPush(): backend.pollNow()

method wakeHandle*(backend: AutoBackend): HANDLE =
  if backend.active == fmDaemon: backend.daemon.wakeHandle() else: 0

method shutdown*(backend: AutoBackend) =
  discard backend   # the daemon keeps serving; nothing to stop on exit

proc takeRemoteArticles*(backend: AutoBackend): seq[DbArticle] =
  ## Remote mode: the articles pulled since the last call (empty otherwise).
  result = move backend.daemon.inbox

proc daemonBackend*(backend: AutoBackend): DaemonBackend = backend.daemon
