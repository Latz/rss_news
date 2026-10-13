## Runs the AutoBackend on its own thread for programs whose UI thread has no worker of its own.
## The UI thread only queues commands and drains events (a Channel each, plus one PostMessage per batch of
## events); every pipe call, including the daemon probe at start, happens here. Programs whose own fetching
## lives on the UI thread (a timer calling feedcore) ask `linkBuiltinActive()` before each own fetch.
## One link per process (the channels are globals).
import std/atomics
import winim/lean
import ./[daemonclient, feedbackend, feedsdb]

type
  LinkConfig* = object
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    setting*: DaemonSetting
    remoteUrl*, remoteToken*: string   ## setting = dsRemote: external daemon
    remoteInsecure*: bool              ## ... accept an untrusted TLS certificate
    remoteCall*: RemoteCall
    feeds*: seq[FeedEntry]         ## the program's own list at start (handed over once, never re-read from here)
    hwnd*: int                     ## receives `msg` whenever events are waiting
    msg*: uint32
    notify*: proc (target: int, msg: uint32) {.nimcall, gcsafe.}   ## wakes the UI thread instead of posting `msg` to `hwnd` (nil = post it)
    pingEveryMs*, statusEveryMs*: int64   ## 0 = defaults (5 min / 60 s); tests shorten them

  LinkEvent* = object
    status*: string                ## full text for the status line, naming the active way
    notice*: string                ## a mode switch, once ("" = none)
    mode*: FeedMode
    modeChanged*: bool
    newData*: bool                 ## daemon mode: read the articles from the DB, then linkAck(upTo)
    upTo*: int64
    articles*: seq[DbArticle]      ## remote mode: the pulled articles themselves (no local DB to read); still linkAck(upTo)
    feedsChanged*: bool            ## the daemon's list differs from the program's: adopt `feeds`
    feeds*: seq[FeedEntry]
    infoValid*: bool
    info*: seq[FeedInfo]           ## answer to linkRequestInfo (daemon mode: last_fetch, articles, errors)

  CmdKind = enum ckRefresh, ckAdd, ckRemove, ckSetFeeds, ckAck, ckInfo, ckQuit
  Cmd = object
    kind: CmdKind
    url, name: string
    feeds: seq[FeedEntry]
    upTo: int64

var
  events: Channel[LinkEvent]
  cmds: Channel[Cmd]
  wakeEvent: HANDLE
  thread: Thread[LinkConfig]
  builtinOn: Atomic[bool]          # the program's own fetching may run (set by the BuiltinHooks)

events.open()
cmds.open()

proc linkBuiltinActive*(): bool = builtinOn.load()

proc send(c: Cmd) =
  cmds.send(c)
  if wakeEvent != 0: discard SetEvent(wakeEvent)

proc linkRefresh*() = send(Cmd(kind: ckRefresh))
proc linkAddFeed*(url, name: string) = send(Cmd(kind: ckAdd, url: url, name: name))
proc linkRemoveFeed*(url: string) = send(Cmd(kind: ckRemove, url: url))
proc linkSetFeeds*(list: seq[FeedEntry]) = send(Cmd(kind: ckSetFeeds, feeds: list))
proc linkAck*(upTo: int64) = send(Cmd(kind: ckAck, upTo: upTo))
proc linkRequestInfo*() = send(Cmd(kind: ckInfo))

proc linkPoll*(): tuple[ok: bool, event: LinkEvent] =
  let r = events.tryRecv()
  (r.dataAvailable, r.msg)

proc body(cfg: LinkConfig) =
  var lastShown = ""
  var lastFeeds = cfg.feeds
  proc post(e: sink LinkEvent) =
    events.send(e)
    if cfg.notify != nil: cfg.notify(cfg.hwnd, cfg.msg)
    elif cfg.hwnd != 0: discard PostMessageW(cast[HWND](cfg.hwnd), UINT(cfg.msg), 0, 0)

  var hooks: BuiltinHooks
  hooks.begin = proc() = builtinOn.store(true)
  hooks.stop = proc() = builtinOn.store(false)
  var ac = AutoConfig(appId: cfg.appId, workDir: cfg.workDir, intervalMinutes: cfg.intervalMinutes,
                      maxAgeDays: cfg.maxAgeDays, setting: cfg.setting,
                      remoteUrl: cfg.remoteUrl, remoteToken: cfg.remoteToken,
                      remoteInsecure: cfg.remoteInsecure, remoteCall: cfg.remoteCall)
  var pending: seq[LinkEvent]       # feed-list changes found while the backend is working
  ac.loadFeeds = proc(): seq[FeedEntry] = cfg.feeds
  ac.saveFeeds = proc(list: seq[FeedEntry]) =
    if list != lastFeeds:
      lastFeeds = list
      pending.add LinkEvent(feedsChanged: true, feeds: list)
  let be = newAutoBackend(ac, hooks)
  if cfg.pingEveryMs > 0: be.pingEveryMs = cfg.pingEveryMs
  if cfg.statusEveryMs > 0: be.statusEveryMs = cfg.statusEveryMs

  proc report(modeChanged, newData: bool, upTo: int64, info: seq[FeedInfo] = @[], infoValid = false) =
    ## One event if anything visible changed (status text, mode, new data, feed list, feed info).
    let text = be.statusText()
    let notice = if modeChanged: be.takeNotice() else: ""
    var e = LinkEvent(status: text, notice: notice, mode: be.mode, modeChanged: modeChanged, newData: newData,
                      upTo: upTo, infoValid: infoValid, info: info)
    if newData: e.articles = be.takeRemoteArticles()
    for p in pending:
      e.feedsChanged = true
      e.feeds = p.feeds
    pending.setLen(0)
    if text != lastShown or modeChanged or newData or e.feedsChanged or infoValid:
      lastShown = text
      post(e)

  be.start()
  report(true, false, 0)            # the first event tells the program which way is active

  while true:
    var quit = false
    var acted = false
    while true:
      let r = cmds.tryRecv()
      if not r.dataAvailable: break
      acted = true
      let c = r.msg
      case c.kind
      of ckRefresh: be.refreshNow()
      of ckAdd: be.addFeed(c.url, c.name)
      of ckRemove: be.removeFeed(c.url)
      of ckSetFeeds: be.setFeeds(c.feeds)
      of ckAck: be.acknowledge(c.upTo)
      of ckInfo:
        let info = be.listFeeds()
        report(false, false, 0, info, true)
      of ckQuit: quit = true
    if quit: break
    let p = be.pollForNew()
    report(p.modeChanged, p.newData, p.upTo)
    let push = be.wakeHandle()          # 0 without a daemon / with an older one: plain timed wait as before
    if push == 0:
      discard WaitForSingleObject(wakeEvent, DWORD(be.waitMs()))
    else:
      var hs = [wakeEvent, push]
      if WaitForMultipleObjects(2, addr hs[0], FALSE, DWORD(be.waitMs())) == WAIT_OBJECT_0 + 1:
        be.pollNow()                    # the daemon delivered: ask for the status right away

proc linkMain(cfg: LinkConfig) {.thread.} =
  {.cast(gcsafe).}:
    body(cfg)

proc startLink*(cfg: LinkConfig) =
  builtinOn.store(false)            # nobody fetches until the first event says which way is active
  wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)
  createThread(thread, linkMain, cfg)

proc stopLink*() =
  ## Does not join and does not unregister: the daemon keeps serving the program.
  send(Cmd(kind: ckQuit))

proc restartLink*(cfg: LinkConfig) =
  ## Applies a changed daemon setting without restarting the program: stops the thread (waits for it, so a call
  ## in flight delays this by up to its timeout), drops events and commands of the old run, starts a new one.
  send(Cmd(kind: ckQuit))
  joinThread(thread)
  while events.tryRecv().dataAvailable: discard
  while cmds.tryRecv().dataAvailable: discard
  discard CloseHandle(wakeEvent)
  startLink(cfg)
