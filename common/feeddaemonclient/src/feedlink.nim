## Runs the AutoBackend on its own thread for programs whose UI thread has no worker of its own.
## The UI thread only queues commands and drains events (a Channel each, plus one PostMessage per batch of
## events); every pipe call, including the daemon probe at start, happens here. Programs whose own fetching
## lives on the UI thread (a timer calling feedcore) ask `linkBuiltinActive()` before each own fetch.
## One link per process (the channels are globals).
import std/[atomics, strutils]
when defined(windows): import winim/lean
else:
  import std/monotimes, std/times
  from std/posix import TPollfd, poll, POLLIN, pipe, fcntl, F_GETFL, F_SETFL, O_NONBLOCK, read, write, close
import ./[daemonclient, feedbackend, feedsdb]

type
  LinkConfig* = object
    appId*, workDir*: string
    intervalMinutes*, maxAgeDays*: int
    maxIntervalMinutes*: int           ## longest gap between polls of a quiet feed; 0 = the daemon's default (1 day)
    setting*: DaemonSetting
    remoteUrl*, remoteToken*: string   ## setting = dsRemote: external daemon
    remoteInsecure*: bool              ## ... accept an untrusted TLS certificate
    remoteCall*: RemoteCall
    feeds*: seq[FeedEntry]         ## the program's own list at start (handed over once, never re-read from here)
    hwnd*: int                     ## receives `msg` whenever events are waiting (Linux: only passed to `notify`)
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
    logValid*: bool
    log*: LogReply                 ## answer to linkRequestLog

  CmdKind = enum ckRefresh, ckAdd, ckRemove, ckSetFeeds, ckAck, ckInfo, ckLog, ckQuit
  Cmd = object
    kind: CmdKind
    url, name: string
    feeds: seq[FeedEntry]
    upTo: int64   # ckAck; for ckLog the number of the last log line already shown

proc noticeIsNews*(event: LinkEvent): bool =
  ## False without a notice, or when the status line already begins with it (so showing both would say it twice).
  event.notice.len > 0 and not event.status.startsWith(event.notice)

var
  events: Channel[LinkEvent]
  commands: Channel[Cmd]
  wakeEvent: (when defined(windows): HANDLE else: array[2, cint])   # Linux: a pipe, send writes one byte
  linkThread: Thread[LinkConfig]
  builtinOn: Atomic[bool]          # the program's own fetching may run (set by the BuiltinHooks)

events.open()
commands.open()

proc linkBuiltinActive*(): bool = builtinOn.load()

proc send(command: Cmd) =
  commands.send(command)
  when defined(windows):
    if wakeEvent != 0: discard SetEvent(wakeEvent)
  else:
    var one = 1'u8
    discard write(wakeEvent[1], addr one, 1)   # non-blocking: a full pipe already wakes the loop

proc linkRefresh*() = send(Cmd(kind: ckRefresh))
proc linkAddFeed*(url, name: string) = send(Cmd(kind: ckAdd, url: url, name: name))
proc linkRemoveFeed*(url: string) = send(Cmd(kind: ckRemove, url: url))
proc linkSetFeeds*(list: seq[FeedEntry]) = send(Cmd(kind: ckSetFeeds, feeds: list))
proc linkAck*(upTo: int64) = send(Cmd(kind: ckAck, upTo: upTo))
proc linkRequestInfo*() = send(Cmd(kind: ckInfo))
proc linkRequestLog*(since: int64) = send(Cmd(kind: ckLog, upTo: since))   ## the daemon's log lines after number `since`; answered with event.logValid

proc linkPoll*(): tuple[ok: bool, event: LinkEvent] =
  let received = events.tryRecv()
  (received.dataAvailable, received.msg)

when defined(windows):
  proc waitForWork(backend: AutoBackend) =
    ## Until a command, news from the daemon or the time for the next poll.
    let daemonWakeHandle = backend.wakeHandle()          # 0 without a daemon / with an older one: plain timed wait as before
    if daemonWakeHandle == 0:
      discard WaitForSingleObject(wakeEvent, DWORD(backend.waitMs()))
    else:
      var waitHandles = [wakeEvent, daemonWakeHandle]
      if WaitForMultipleObjects(2, addr waitHandles[0], FALSE, DWORD(backend.waitMs())) == WAIT_OBJECT_0 + 1:
        backend.pollNow()                    # the daemon delivered: ask for the status right away
else:
  proc emptyWakePipe() =
    var bytes: array[64, uint8]
    while read(wakeEvent[0], addr bytes[0], bytes.len) > 0: discard

  proc waitForWork(backend: AutoBackend) =
    ## Until a command, news from the daemon or the time for the next poll.
    # one poll on {wake pipe, push connection}: a command ends the wait at once, so does news from the daemon
    let deadline = getMonoTime() + initDuration(milliseconds = backend.waitMs())
    while true:
      let left = (deadline - getMonoTime()).inMilliseconds
      if left <= 0: break
      let pushFd = backend.wakeHandle()
      var fds = [TPollfd(fd: wakeEvent[0], events: POLLIN), TPollfd(fd: cint(pushFd), events: POLLIN)]
      if poll(addr fds[0], (if pushFd > 0: 2 else: 1), cint(left)) <= 0: continue   # timeout (left <= 0 next) or EINTR
      if fds[0].revents != 0:
        emptyWakePipe()
        break
      if fds[1].revents != 0:
        backend.pollSoon()                   # an event: ask right away; a heartbeat: keep waiting; a hangup: closed
        if backend.waitMs() <= 200: break      # it was news: poll now

proc body(config: LinkConfig) =
  var lastShown = ""
  var lastFeeds = config.feeds
  proc post(event: sink LinkEvent) =
    events.send(event)
    if config.notify != nil: config.notify(config.hwnd, config.msg)
    else:
      when defined(windows):
        if config.hwnd != 0: discard PostMessageW(HWND(config.hwnd), UINT(config.msg), 0, 0)

  var hooks: BuiltinHooks
  hooks.begin = proc() = builtinOn.store(true)
  hooks.stop = proc() = builtinOn.store(false)
  var autoConfig = AutoConfig(appId: config.appId, workDir: config.workDir, intervalMinutes: config.intervalMinutes,
                            maxIntervalMinutes: config.maxIntervalMinutes,
                            maxAgeDays: config.maxAgeDays, setting: config.setting,
                            remoteUrl: config.remoteUrl, remoteToken: config.remoteToken,
                            remoteInsecure: config.remoteInsecure, remoteCall: config.remoteCall)
  var pending: seq[LinkEvent]       # feed-list changes found while the backend is working
  autoConfig.loadFeeds = proc(): seq[FeedEntry] = config.feeds
  autoConfig.saveFeeds = proc(list: seq[FeedEntry]) =
    if list != lastFeeds:
      lastFeeds = list
      pending.add LinkEvent(feedsChanged: true, feeds: list)
  let backend = newAutoBackend(autoConfig, hooks)
  if config.pingEveryMs > 0: backend.pingEveryMs = config.pingEveryMs
  if config.statusEveryMs > 0: backend.statusEveryMs = config.statusEveryMs

  proc report(modeChanged, newData: bool, upTo: int64, info: seq[FeedInfo] = @[], infoValid = false) =
    ## One event if anything visible changed (status text, mode, new data, feed list, feed info).
    let text = backend.statusText()
    let notice = if modeChanged: backend.takeNotice() else: ""
    var event = LinkEvent(status: text, notice: notice, mode: backend.mode, modeChanged: modeChanged, newData: newData,
                      upTo: upTo, infoValid: infoValid, info: info)
    if newData: event.articles = backend.takeRemoteArticles()
    for pendingEvent in pending:
      event.feedsChanged = true
      event.feeds = pendingEvent.feeds
    pending.setLen(0)
    if text != lastShown or modeChanged or newData or event.feedsChanged or infoValid:
      lastShown = text
      post(event)

  proc runCommands(): bool =
    ## Everything queued since the last look; true: quit.
    while true:
      let received = commands.tryRecv()
      if not received.dataAvailable: break
      let command = received.msg
      case command.kind
      of ckRefresh: backend.refreshNow()
      of ckAdd: backend.addFeed(command.url, command.name)
      of ckRemove: backend.removeFeed(command.url)
      of ckSetFeeds: backend.setFeeds(command.feeds)
      of ckAck: backend.acknowledge(command.upTo)
      of ckInfo:
        let info = backend.listFeeds()
        report(false, false, 0, info, true)
      of ckLog: post(LinkEvent(status: lastShown, logValid: true, log: backend.logLines(command.upTo)))
      of ckQuit: result = true

  backend.start()
  report(true, false, 0)            # the first event tells the program which way is active

  while not runCommands():
    let pollResult = backend.pollForNew()
    report(pollResult.modeChanged, pollResult.newData, pollResult.upTo)
    waitForWork(backend)

proc linkMain(config: LinkConfig) {.thread.} =
  # nimqc:ignore(sink/cast) reason="shares only channels and an atomic with other threads; the hooks are made in this thread"
  {.cast(gcsafe).}:
    body(config)

proc startLink*(config: LinkConfig) =
  builtinOn.store(false)            # nobody fetches until the first event says which way is active
  when defined(windows): wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)
  else:
    if pipe(wakeEvent) != 0: raise newException(OSError, "feedlink: cannot create the wake pipe")
    for pipeEnd in wakeEvent: discard fcntl(pipeEnd, F_SETFL, fcntl(pipeEnd, F_GETFL) or O_NONBLOCK)
  createThread(linkThread, linkMain, config)

proc stopLink*() =
  ## Does not join and does not unregister: the daemon keeps serving the program.
  send(Cmd(kind: ckQuit))

proc restartLink*(config: LinkConfig) =
  ## Applies a changed daemon setting without restarting the program: stops the thread (waits for it, so a call
  ## in flight delays this by up to its timeout), drops events and commands of the old run, starts a new one.
  send(Cmd(kind: ckQuit))
  joinThread(linkThread)
  while events.tryRecv().dataAvailable: discard
  while commands.tryRecv().dataAvailable: discard
  when defined(windows): discard CloseHandle(wakeEvent)
  else:
    for pipeEnd in wakeEvent: discard close(pipeEnd)
  startLink(config)
