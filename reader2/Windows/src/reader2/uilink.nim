## Fetching: the own refresh, the link to a feed daemon, and the settings window that configures both.
import std/[times, sets, os]
import winim/lean
import glassui/[glassdialog]
import feedcore/fetcher
import store/store, refresh/refresh
import daemonfeed, settings, settingsdlg, feedlink, uistate, uimodel
from feedbackend import fmBuiltin, dsRemote

proc startRefreshNow*(r: Reader, manual = true) =
  if r.refreshing: return
  r.lastRefresh = epochTime()
  if r.db.startRefresh(r.stateFile, defaultPolicy(manual),
                       proc (context: int) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(context), nil, FALSE),
                       int(r.dialog.hwnd)):
    r.refreshing = true
    r.status = "Refreshing ..."
    discard SetTimer(r.dialog.hwnd, RefreshTimer, 500, redrawTick)   # the fetcher notifies only at the end: show progress

proc collectRefresh*(r: Reader) =
  let c = r.db.pollRefresh()
  if c.changed: r.reload()
  if not c.ready:
    r.status = "Refreshing ... " & $(c.outcome.feedsOk + c.outcome.feedsFailed) & " feeds, " & $c.outcome.newStories & " new"
    return
  r.refreshing = false
  discard KillTimer(r.dialog.hwnd, RefreshTimer)
  r.status = $c.outcome.newStories & " new stories, " & $c.outcome.feedsFailed & " feeds failed"

proc linkConfig*(r: Reader): LinkConfig =
  ## How the feedlink thread is started: the local pipe daemon, an external one over HTTP, or none.
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: r.stateFile.parentDir, intervalMinutes: AutoRefreshSec div 60, maxAgeDays: 0,
             setting: r.daemon.setting, remoteUrl: r.daemon.url, remoteToken: r.daemon.token,
             remoteInsecure: r.daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: r.db.toEntries(),
             hwnd: int(r.dialog.hwnd),
             notify: proc (target: int, msg: uint32) {.nimcall, gcsafe.} = discard InvalidateRect(HWND(target), nil, FALSE))

proc adoptFeeds(r: Reader, event: auto) =
  var known = initHashSet[string]()
  for e in event.feeds: known.incl e.url
  for f in r.feeds:   # feeds imported after the daemon took the list over are subscribed now
    if f.url notin known: linkAddFeed(f.url, f.title)
  if r.db.adoptDaemonFeeds(event.feeds): r.reloadCounts()

proc takeNewData(r: Reader, event: auto) =
  var added = 0
  if r.daemon.setting == dsRemote: added = r.db.storeArticles(event.articles)   # external: the articles came over HTTP
  else: (added, r.daemonRowid) = r.db.mergeDaemonRows(daemonDbPath(r.stateFile.parentDir), r.daemonRowid)
  if added > 0: r.reload()
  linkAck(event.upTo)   # the stories are stored: acknowledge exactly that far

proc takeEvent(r: Reader, event: auto) =
  if not r.refreshing: r.status = event.status
  if event.feedsChanged: r.adoptFeeds(event)
  if event.infoValid: r.daemonInfo = event.info
  if event.modeChanged or event.newData: linkRequestInfo()   # the intervals are known before the settings are opened
  if event.modeChanged and event.mode == fmBuiltin: r.startRefreshNow(manual = false)   # the own fetching takes over
  if event.newData: r.takeNewData(event)

proc collectLink*(r: Reader) =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    r.takeEvent(event)

proc applyLook(r: Reader, look: LookSettings) =
  try: saveLook(r.stateFile.parentDir, look)
  except CatchableError as e: r.status = "Settings not saved: " & e.msg
  if look.layout != r.look.layout: r.reading = false
  r.look = look
  r.setImages(r.images)   # pictures switched on: load the current story's pictures now

proc applyDaemon(r: Reader, daemon: DaemonSettings) =
  try: saveDaemonSettings(r.stateFile.parentDir, daemon)
  except CatchableError as e: r.status = "Settings not saved: " & e.msg
  r.daemon = daemon
  r.daemonRowid = 0                # a different daemon, a different feeds.db position
  restartLink(r.linkConfig())

proc applySettings(r: Reader, res: SettingsResult) =
  if res.look != r.look: r.applyLook(res.look)
  if res.feedsChanged:
    r.db.applyFeedRows(res.feeds)
    r.feedId = 0; r.folderId = 0; r.cellHour = 0; r.sel = -1   # the selected feed may be gone
    r.reload()
  if res.daemon != r.daemon: r.applyDaemon(res.daemon)
  if res.feedsChanged:
    linkSetFeeds(r.db.toEntries())   # after a restart too: restartLink drops queued commands
    if linkBuiltinActive(): r.startRefreshNow()

proc openSettings*(r: Reader) =
  linkRequestInfo()   # fresher intervals the next time
  showSettings(r.dialog.hwnd, r.db.feedRows(), r.daemon, r.look, daemonInfo = (if linkBuiltinActive(): @[] else: r.daemonInfo),
               onOk = proc (res: SettingsResult) = r.applySettings(res))
