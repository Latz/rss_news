## FeedBackend: the one interface a program talks to for "where do my articles come from".
##   DaemonBackend  every call is a pipe action; fetches and parses nothing itself
##   BuiltinBackend the program's own feedcore fetching, attached through hooks (code stays in the program)
##   AutoBackend    owns both, picks one at start, watches for the daemon appearing / vanishing and switches
## The program only holds an AutoBackend (as FeedBackend) and never asks which mode is active, except to decide
## where articles come from: in daemon mode it reads them from its DB and acknowledges them, in builtin mode its
## own fetch cycle writes them. Everything here runs on the program's background thread, never on the UI thread
## (daemon calls block for up to 2 s).
import std/[json, times, monotimes]
import winim/lean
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

  FeedBackend* = ref object of RootObj

method start*(b: FeedBackend) {.base.} = discard
method addFeed*(b: FeedBackend, url, name: string) {.base.} = discard
method removeFeed*(b: FeedBackend, url: string) {.base.} = discard
method setFeeds*(b: FeedBackend, list: seq[FeedEntry]) {.base.} = discard
method listFeeds*(b: FeedBackend): seq[FeedInfo] {.base.} = discard
method refreshNow*(b: FeedBackend) {.base.} = discard
method pollForNew*(b: FeedBackend): PollResult {.base.} = discard
method acknowledge*(b: FeedBackend, upTo: int64) {.base.} = discard
method shutdown*(b: FeedBackend) {.base.} = discard
method mode*(b: FeedBackend): FeedMode {.base.} = fmBuiltin
method statusText*(b: FeedBackend): string {.base.} = ""
method takeNotice*(b: FeedBackend): string {.base.} = ""
method waitMs*(b: FeedBackend): int {.base.} = 3_600_000   ## how long the owner may sleep before the next pollForNew
method pollSoon*(b: FeedBackend) {.base.} = discard   ## makes the next pollForNew ask right away (after a wakeHandle signal)
method wakeHandle*(b: FeedBackend): HANDLE {.base.} = 0
  ## Push: a handle that becomes signalled when the daemon has delivered new articles (0 = none, only polling).
  ## The owner waits on it next to its own events, and on a signal calls pollForNew right away (AutoBackend.pollNow);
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

proc apply(b: BuiltinBackend) =
  if b.hooks.applyFeeds != nil: b.hooks.applyFeeds(b.feeds)

method start*(b: BuiltinBackend) =
  if b.hooks.begin != nil: b.hooks.begin()
method addFeed*(b: BuiltinBackend, url, name: string) =
  for f in b.feeds.mitems:
    if f.url == url:
      f.enabled = true
      if name.len > 0: f.name = name
      b.apply(); return
  b.feeds.add FeedEntry(url: url, name: name, enabled: true)
  b.apply()
method removeFeed*(b: BuiltinBackend, url: string) =
  var kept: seq[FeedEntry]
  for f in b.feeds:
    if f.url != url: kept.add f
  b.feeds = kept
  b.apply()
method setFeeds*(b: BuiltinBackend, list: seq[FeedEntry]) =
  b.feeds = list
  b.apply()
method listFeeds*(b: BuiltinBackend): seq[FeedInfo] =
  for f in b.feeds: result.add FeedInfo(url: f.url, name: f.name, disabled: not f.enabled)
method refreshNow*(b: BuiltinBackend) =
  if b.hooks.refresh != nil: b.hooks.refresh()
method acknowledge*(b: BuiltinBackend, upTo: int64) = discard   # nothing to acknowledge: it wrote the articles itself
method shutdown*(b: BuiltinBackend) =
  if b.hooks.stop != nil: b.hooks.stop()

# -- Daemon --------------------------------------------------------------------------

type
  DaemonBackend* = ref object of FeedBackend
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    failStreak*: int                 ## consecutive calls that ended in "daemon not reachable"
    status*: DaemonStatus
    feedInfo*: seq[FeedInfo]
    lastSeen: int64                  ## highest delivered_up_to already reported by pollForNew
    remoteUrl, remoteToken: string   ## external daemon (remoteCall != nil): HTTP instead of the pipe
    remoteInsecure: bool             ## accept an untrusted / mismatching TLS certificate
    remoteCall: RemoteCall
    inbox: seq[DbArticle]            ## remote mode: pulled articles waiting for the program (takeRemoteArticles)
    notifyHandle: HANDLE             ## the daemon's delivery event (SYNCHRONIZE only), 0 = older daemon / not available

proc newDaemonBackend*(appId, workDir: string, intervalMinutes, maxAgeDays: int): DaemonBackend =
  DaemonBackend(appId: appId, workDir: workDir, intervalMinutes: intervalMinutes, maxAgeDays: maxAgeDays)

proc isRemote*(d: DaemonBackend): bool = d.remoteCall != nil

proc call(d: DaemonBackend, req: JsonNode): JsonNode =
  if not req.hasKey("app_id") and req{"action"}.getStr() != "ping": req["app_id"] = %d.appId
  result = if d.isRemote: d.remoteCall(d.remoteUrl, d.remoteToken, d.remoteInsecure, req) else: daemonCall(req)
  if not result.isOk and result.errorText == NotReachable: inc d.failStreak
  else: d.failStreak = 0

proc closeNotify(d: DaemonBackend) =
  if d.notifyHandle != 0:
    discard CloseHandle(d.notifyHandle)
    d.notifyHandle = 0

proc friendlyError(r: JsonNode): string =
  if r.errorText == NotReachable: "daemon not found" else: "Daemon: " & r.errorText

proc enabledSpecs(list: seq[FeedEntry]): JsonNode =
  result = newJArray()
  for f in list:
    if f.enabled: result.add %*{"url": f.url, "name": f.name}

proc parseFeedInfo(r: JsonNode): seq[FeedInfo] =
  for f in r{"feeds"}:
    var i = FeedInfo(url: f{"url"}.getStr(), name: f{"name"}.getStr(), lastFetch: f{"last_fetch"}.getStr(),
                     articles: f{"articles"}.getInt())
    if f.hasKey("http_status"):
      i.hasState = true
      i.httpStatus = f{"http_status"}.getInt()
      i.consecutiveErrors = f{"consecutive_errors"}.getInt()
      i.disabled = f{"disabled"}.getBool()
    result.add i

proc parseStatus(r: JsonNode, appId: string): DaemonStatus =
  for a in r{"apps"}:
    if a{"app_id"}.getStr() != appId: continue
    return DaemonStatus(known: true, authorized: a{"authorized"}.getBool(), lastRun: a{"last_run"}.getStr(),
                        lastStatus: a{"last_status"}.getStr(), lastNew: a{"last_new"}.getInt(),
                        feeds: a{"feeds"}.getInt(), delivered: a{"delivered_up_to"}.getBiggestInt(),
                        acked: a{"acked_up_to"}.getBiggestInt(), unacked: a{"unacked"}.getBiggestInt())

proc ping*(d: DaemonBackend): string =
  ## "" = daemon answered ok, else the reason. (Remote: also proves the token is accepted.)
  let r = d.call(%*{"action": "ping"})
  if r.isOk: "" else: friendlyError(r)

proc engage*(d: DaemonBackend, local: seq[FeedEntry]): string =
  ## register, then hand over `local` once if the daemon holds no subscriptions yet. "" = ok, else the reason.
  ## (feeds_file is not used: set_feeds does the same one-time import and works with any list format.)
  var req = %*{"action": "register", "interval_minutes": d.intervalMinutes}
  if not d.isRemote:                           # the pipe daemon writes into work_dir and signals an event; HTTP has neither
    req["work_dir"] = %d.workDir
    req["notify"] = %true
  if d.maxAgeDays > 0 and not d.isRemote: req["max_age_days"] = %d.maxAgeDays   # 0 = the program has no such setting: the daemon's default
  var r = d.call(req)
  if not r.isOk: return friendlyError(r)
  d.lastSeen = r{"acked_up_to"}.getBiggestInt()
  d.closeNotify()
  let evName = r{"notify_event"}.getStr()      # absent on an older daemon: polling only, as before
  if evName.len > 0: d.notifyHandle = OpenEventW(SYNCHRONIZE, FALSE, evName)
  r = d.call(%*{"action": "list_feeds"})
  if not r.isOk: return friendlyError(r)
  if r{"feeds"}.len == 0 and enabledSpecs(local).len > 0:
    let s = d.call(%*{"action": "set_feeds", "feeds": enabledSpecs(local)})
    if not s.isOk: return friendlyError(s)
    r = d.call(%*{"action": "list_feeds"})
    if not r.isOk: return friendlyError(r)
  d.feedInfo = parseFeedInfo(r)
  d.status = DaemonStatus()
  ""

proc refreshStatus*(d: DaemonBackend): bool =
  ## One retry on "not reachable" so a vanished daemon is noticed within one poll.
  var r = d.call(%*{"action": "status"})
  if not r.isOk and r.errorText == NotReachable: r = d.call(%*{"action": "status"})
  if not r.isOk: return false
  d.status = parseStatus(r, d.appId)
  if d.isRemote: d.status.authorized = true   # the bearer token already proved who we are; the Linux status has no such field
  true

method start*(d: DaemonBackend) = discard d.engage(@[])
method addFeed*(d: DaemonBackend, url, name: string) =
  discard d.call(%*{"action": "subscribe", "url": url, "name": name, "interval_minutes": d.intervalMinutes})
method removeFeed*(d: DaemonBackend, url: string) = discard d.call(%*{"action": "unsubscribe", "url": url})
method setFeeds*(d: DaemonBackend, list: seq[FeedEntry]) =
  discard d.call(%*{"action": "set_feeds", "feeds": enabledSpecs(list)})
method listFeeds*(d: DaemonBackend): seq[FeedInfo] =
  let r = d.call(%*{"action": "list_feeds"})
  if r.isOk: d.feedInfo = parseFeedInfo(r)
  d.feedInfo
method refreshNow*(d: DaemonBackend) = discard d.call(%*{"action": "refresh"})
proc pullArticles(d: DaemonBackend): PollResult =
  ## Remote: fetch what is new over HTTP (the articles land in `inbox`, not in a feeds.db).
  for _ in 1 .. 5:                           # `more` = the daemon holds further pages
    let r = d.call(%*{"action": "articles", "after_id": d.lastSeen, "limit": 1000})
    if not r.isOk: return
    for a in r{"articles"}:
      d.inbox.add DbArticle(rowid: a{"id"}.getBiggestInt(), feedUrl: a{"feed_url"}.getStr(),
                            feedTitle: a{"feed_title"}.getStr(), title: a{"title"}.getStr(), url: a{"url"}.getStr(),
                            guid: a{"guid"}.getStr(), summary: a{"summary"}.getStr(), content: a{"content"}.getStr(),
                            imageUrl: a{"image_url"}.getStr(), publishedAt: a{"published_at"}.getBiggestInt(),
                            author: a{"author"}.getStr())
    let last = r{"last_id"}.getBiggestInt()
    if last > d.lastSeen:
      d.lastSeen = last
      result = PollResult(newData: true, upTo: last)
    if not r{"more"}.getBool(): break

method pollForNew*(d: DaemonBackend): PollResult =
  if d.isRemote:
    result = d.pullArticles()
    discard d.refreshStatus()                # for the status line
    return
  if not d.refreshStatus() or not d.status.known: return
  if d.status.delivered > d.lastSeen:
    d.lastSeen = d.status.delivered
    result = PollResult(newData: true, upTo: d.status.delivered)
method acknowledge*(d: DaemonBackend, upTo: int64) =
  discard d.call(%*{"action": "ack", "up_to_id": upTo})
  discard d.refreshStatus()                 # so the display shows the new unacked count
method mode*(d: DaemonBackend): FeedMode = fmDaemon
method wakeHandle*(d: DaemonBackend): HANDLE = d.notifyHandle

proc formatLastRun*(iso: string): string =
  if iso.len == 0: return "none yet"
  try: parse(iso, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).local.format("yyyy-MM-dd HH:mm")
  except CatchableError: iso

proc daemonText*(s: DaemonStatus, remote = false): string =
  result = if remote: "External feed daemon active" else: "Feed daemon active"
  if remote:
    if s.known: result &= " · " & $s.feeds & " feeds · " & $s.unacked & " unacknowledged"
    return
  if not s.known: return
  if not s.authorized: return result & " · waiting for sign-in"
  result &= " · last fetch " & formatLastRun(s.lastRun) & " · " & $s.feeds & " feeds · " & $s.unacked & " unacknowledged"

proc builtinText*(reason: string): string =
  result = "Built-in fetching"
  if reason.len > 0: result &= " (" & reason & ")"

# -- Auto ----------------------------------------------------------------------------

type
  AutoConfig* = object
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    setting*: DaemonSetting
    remoteUrl*, remoteToken*: string       ## dsRemote: base URL and bearer token of the external daemon
    remoteInsecure*: bool                  ## dsRemote: accept an untrusted TLS certificate
    remoteCall*: RemoteCall                ## dsRemote: the HTTP transport
    loadFeeds*: proc(): seq[FeedEntry] {.closure.}          ## the program's own feed list (the cache)
    saveFeeds*: proc(list: seq[FeedEntry]) {.closure.}

  AutoBackend* = ref object of FeedBackend
    cfg: AutoConfig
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

const FollowUpDelaysMs = [3_000'i64, 10_000, 30_000]

proc newAutoBackend*(cfg: AutoConfig, hooks: BuiltinHooks): AutoBackend =
  result = AutoBackend(cfg: cfg, builtin: newBuiltinBackend(hooks),
                       daemon: newDaemonBackend(cfg.appId, cfg.workDir, cfg.intervalMinutes, cfg.maxAgeDays),
                       pingEveryMs: 300_000, statusEveryMs: 60_000)
  if cfg.setting == dsRemote:
    if cfg.remoteCall == nil or cfg.remoteUrl.len == 0:
      result.cfg.setting = dsNever           # nothing to connect to: behave as "daemon off"
    else:
      result.daemon.remoteUrl = cfg.remoteUrl
      result.daemon.remoteToken = cfg.remoteToken
      result.daemon.remoteInsecure = cfg.remoteInsecure
      result.daemon.remoteCall = cfg.remoteCall

proc saveCache(a: AutoBackend) =
  if a.cfg.saveFeeds != nil: a.cfg.saveFeeds(a.feeds)

proc scheduleFollowUps(a: AutoBackend) =
  let now = nowMs()
  for d in FollowUpDelaysMs: a.followUps.add now + d

proc mergeDaemonList(a: AutoBackend) =
  ## The daemon is authoritative for what is subscribed; entries the user disabled stay in the cache.
  var merged: seq[FeedEntry]
  for i in a.daemon.feedInfo:
    var name = i.name
    if name.len == 0:
      for f in a.feeds:
        if f.url == i.url: name = f.name
    merged.add FeedEntry(url: i.url, name: name, enabled: true)
  for f in a.feeds:
    if not f.enabled:
      var dup = false
      for m in merged:
        if m.url == f.url: dup = true
      if not dup: merged.add f
  a.feeds = merged
  a.saveCache()

proc goBuiltin(a: AutoBackend, why: string, announce: bool) =
  a.active = fmBuiltin
  a.daemon.closeNotify()
  a.reason = why
  a.builtin.setFeeds(a.feeds)
  a.builtin.start()
  a.nextPing = nowMs() + a.pingEveryMs
  a.followUps.setLen(0)
  if announce:
    a.notice = "Feed daemon no longer reachable – built-in fetching active"
    a.changed = true

proc tryDaemon(a: AutoBackend): bool =
  ## ping, then register. On success the mode is daemon; otherwise `reason` says why not.
  let p = a.daemon.ping()
  if p.len > 0:
    a.reason = p
    return false
  let e = a.daemon.engage(a.feeds)
  if e.len > 0:
    a.reason = e
    return false
  a.mergeDaemonList()
  a.active = fmDaemon
  a.reason = ""
  a.nextStatus = 0                 # first status poll right away, then again while the daemon fetches
  a.scheduleFollowUps()
  true

method start*(a: AutoBackend) =
  a.feeds = if a.cfg.loadFeeds != nil: a.cfg.loadFeeds() else: @[]
  if a.cfg.setting == dsNever:
    a.goBuiltin("daemon switched off", false)
  elif a.tryDaemon():
    a.notice = "Feed daemon active"
    a.changed = true
  else:
    a.goBuiltin(if a.reason == "daemon not found": "daemon not found" else: a.reason, false)
    a.notice = builtinText(a.reason)

proc checkFallback(a: AutoBackend) =
  if a.active == fmDaemon and a.daemon.failStreak >= 2:
    a.daemon.failStreak = 0
    a.goBuiltin("daemon no longer reachable", true)

method mode*(a: AutoBackend): FeedMode = a.active

method statusText*(a: AutoBackend): string =
  if a.active == fmDaemon: daemonText(a.daemon.status, a.daemon.isRemote) else: builtinText(a.reason)

method takeNotice*(a: AutoBackend): string =
  result = a.notice
  a.notice = ""

method addFeed*(a: AutoBackend, url, name: string) =
  var found = false
  for f in a.feeds.mitems:
    if f.url == url:
      f.enabled = true
      if name.len > 0: f.name = name
      found = true
  if not found: a.feeds.add FeedEntry(url: url, name: name, enabled: true)
  a.saveCache()
  if a.active == fmDaemon:
    a.daemon.addFeed(url, name)
    a.scheduleFollowUps()
    a.checkFallback()
  else:
    a.builtin.addFeed(url, name)

method removeFeed*(a: AutoBackend, url: string) =
  var kept: seq[FeedEntry]
  for f in a.feeds:
    if f.url != url: kept.add f
  a.feeds = kept
  a.saveCache()
  if a.active == fmDaemon:
    a.daemon.removeFeed(url)
    a.checkFallback()
  else:
    a.builtin.removeFeed(url)

method setFeeds*(a: AutoBackend, list: seq[FeedEntry]) =
  ## `list` may contain disabled entries: they stay in the cache but are not subscribed anywhere.
  a.feeds = list
  a.saveCache()
  if a.active == fmDaemon:
    a.daemon.setFeeds(list)
    a.scheduleFollowUps()
    a.checkFallback()
  else:
    a.builtin.setFeeds(list)

method listFeeds*(a: AutoBackend): seq[FeedInfo] =
  if a.active == fmDaemon:
    result = a.daemon.listFeeds()
    if a.daemon.failStreak == 0: a.mergeDaemonList()
    a.checkFallback()
    if a.active == fmDaemon:
      for f in a.feeds:            # disabled feeds are not subscribed, but the dialog still lists them
        if not f.enabled: result.add FeedInfo(url: f.url, name: f.name, disabled: true)
      return
  result = @[]
  for f in a.feeds: result.add FeedInfo(url: f.url, name: f.name, disabled: not f.enabled)

method refreshNow*(a: AutoBackend) =
  if a.active == fmDaemon:
    a.daemon.refreshNow()
    a.scheduleFollowUps()
    a.checkFallback()
  else:
    if a.cfg.setting != dsNever: a.nextPing = 0   # a manual refresh looks for the daemon again right away
    a.builtin.refreshNow()

method pollForNew*(a: AutoBackend): PollResult =
  let now = nowMs()
  case a.active
  of fmDaemon:
    var due = now >= a.nextStatus
    while a.followUps.len > 0 and a.followUps[0] <= now:
      a.followUps.delete(0)
      due = true
    if due:
      a.nextStatus = now + a.statusEveryMs
      result = a.daemon.pollForNew()
      a.checkFallback()
  of fmBuiltin:
    if a.cfg.setting != dsNever and now >= a.nextPing:
      a.nextPing = now + a.pingEveryMs
      if a.tryDaemon():
        a.builtin.shutdown()          # never both at once: stop the own fetching, the daemon takes over
        a.notice = "Feed daemon found – switching to the feed daemon"
        a.changed = true
        result = a.daemon.pollForNew()
  if a.changed:
    a.changed = false
    result.modeChanged = true

proc pollNow*(a: AutoBackend) =
  ## Makes the next pollForNew ask the daemon / look for it right away.
  a.nextStatus = 0
  a.nextPing = 0

method acknowledge*(a: AutoBackend, upTo: int64) =
  if a.active == fmDaemon:
    a.daemon.acknowledge(upTo)
    a.checkFallback()

method waitMs*(a: AutoBackend): int =
  let now = nowMs()
  var due = if a.active == fmDaemon: a.nextStatus
            elif a.cfg.setting != dsNever: a.nextPing
            else: now + 3_600_000
  if a.active == fmDaemon:
    for f in a.followUps: due = min(due, f)
  int(max(200'i64, min(due - now, 3_600_000'i64)))

method pollSoon*(a: AutoBackend) = a.pollNow()

method wakeHandle*(a: AutoBackend): HANDLE =
  if a.active == fmDaemon: a.daemon.notifyHandle else: 0

method shutdown*(a: AutoBackend) = discard   # the daemon keeps serving; nothing to stop on exit

proc takeRemoteArticles*(a: AutoBackend): seq[DbArticle] =
  ## Remote mode: the articles pulled since the last call (empty otherwise).
  result = move a.daemon.inbox

proc daemonBackend*(a: AutoBackend): DaemonBackend = a.daemon
