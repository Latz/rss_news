## The feed daemon's side: how to reach it, and what it reports.
##
## Input:  the events of the feedlink thread (stories, feed list, feed state, log, mode), the daemon's settings.
## Output: its stories, feeds and errors in the database, the lists rebuilt; the header counter; the lines for the log window.
##         linkConfig: the settings for the link.
import std/[times, sets, strutils]
import feedlink, feedbackend
import queries/queries
from sqlite import exec
import reader2/daemonfeed, reader2/settings
import win, logwin
import ../state/state, ../model/model
import ownfetch

proc linkConfig*(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 120, appId: AppId, workDir: workDir, intervalMinutes: 0, maxAgeDays: 0,   # 0: the daemon decides when feeds are fetched
             setting: daemon.setting, remoteUrl: daemon.url, remoteToken: daemon.token,
             remoteInsecure: daemon.insecure, remoteCall: daemonfeed.remoteCall, feeds: database.toEntries(),
             hwnd: int(hwnd), notify: wake)

var daemonInfo*: seq[feedbackend.FeedInfo]   # the daemon's per-feed state (check intervals for the settings window)

proc daemonError(info: feedbackend.FeedInfo): string =
  ## feed.error for a feed the daemon fetches: its HTTP status and failures in a row ("" = fine or not fetched yet).
  if info.disabled: return "disabled by the feed daemon" & (if info.httpStatus > 0: " (HTTP " & $info.httpStatus & ")" else: "")
  if info.consecutiveErrors <= 0 and info.httpStatus < 400: return ""   # 404s are counted apart by the daemon: the status tells
  result = if info.httpStatus > 0 and info.httpStatus notin 200 .. 399: "HTTP " & $info.httpStatus else: "fetch failed"
  if info.consecutiveErrors > 1: result.add " (" & $info.consecutiveErrors & "x in a row)"

proc daemonTime*(iso: string): int64 =
  ## The daemon's "2026-11-21T17:09:58Z" (UTC) as unix time; 0 when empty or not in that form.
  try: parse(iso, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).toTime().toUnix() except CatchableError: 0'i64

proc takeDaemonErrors() =
  ## The daemon's per-feed state shows in feed.error (⚠ ERRORS, red dot, header count) as the own fetcher's does.
  var errors: seq[tuple[url, error: string, lastFetch: int64]]
  for info in daemonInfo:
    if info.hasState: errors.add (info.url, daemonError(info), daemonTime(info.lastFetch))
  if database.setFeedErrors(errors):
    reloadCounts()
    rebuildView()

proc forFeedMatrix(line: string, urls: HashSet[string]): bool =
  ## Daemon log lines that concern the FeedMatrix: its own feeds ("feed <url>: ...") and the lines about the FeedMatrix itself.
  let logText = if line.len > 21: line[21 .. ^1] else: line   # after "yyyy-MM-dd HH:mm:ss  "
  if logText.startsWith("feedmatrix:") or logText.startsWith("registered feedmatrix "): return true
  if not logText.startsWith("feed "): return false
  let colon = logText.find(": ", 5)
  colon > 5 and logText[5 ..< colon] in urls

var lastInfoAsk = 0.0

var lastErrorsTake = 0.0

proc countFetchedSince*(infos: seq[feedbackend.FeedInfo], markIso: string): tuple[count: int, newest: string] =
  ## Feeds the daemon fetched after `markIso` (its ISO times compare as strings) and the latest fetch time seen.
  result.newest = markIso
  for info in infos:
    if info.hasState and info.lastFetch > markIso:
      inc result.count
      if info.lastFetch > result.newest: result.newest = info.lastFetch

proc daemonBusy() =
  ## The header counter stays 20 s after the last growth; DaemonTimer asks for fresh numbers meanwhile. After a quiet
  ## spell the next fetching starts a new count.
  if epochTime() > daemonShownUntil:
    daemonFetched = 0
    daemonNew = 0
  daemonShownUntil = epochTime() + 20
  setTimer(DaemonTimer, 2000)

proc daemonTick*() =
  linkRequestInfo()
  if epochTime() > daemonShownUntil: killTimer(DaemonTimer)

proc daemonWatch*() =
  ## At start: the daemon is probably fetching right now; watch it for 30 s, longer while it keeps going.
  daemonMark = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  daemonShownUntil = epochTime() + 30
  setTimer(DaemonTimer, 2000)

proc daemonFeedsArrived*(feeds: seq[FeedEntry]) =
  ## The daemon's feed list differs from the program's. Normally it is adopted; after feeds.json was edited while
  ## FeedMatrix was closed the file wins once, else the daemon's stale list would bring removed feeds back.
  if feedsFileWins:
    feedsFileWins = false
    linkSetFeeds(database.toEntries())
    return
  var known = initHashSet[string]()
  for entry in feeds: known.incl entry.url
  for feed in feedList:   # feeds added while the daemon was away are subscribed now
    if feed.url notin known: linkAddFeed(feed.url, feed.title)
  if database.adoptDaemonFeeds(feeds):
    reloadCounts()
    writeFeedsFile()

proc takeDaemonInfo(info: typeof(daemonInfo)) =
  ## The daemon's feed state: counts what it fetched since the last look, takes over its errors.
  daemonInfo = info
  if linkBuiltinActive(): return
  let seen = countFetchedSince(daemonInfo, daemonMark)
  if seen.count > 0:
    daemonBusy()
    daemonFetched += seen.count
    daemonMark = seen.newest
  if epochTime() - lastErrorsTake > 30:   # the 2 s asks of DaemonTimer need no DB pass each
    lastErrorsTake = epochTime()
    takeDaemonErrors()

proc takeDaemonStories(event: LinkEvent) =
  # an external daemon hands the articles over, so does the Linux daemon (also local); the local Windows daemon
  # writes them into feeds.db
  var added = if event.articles.len > 0: database.storeArticles(event.articles) else: 0
  if daemon.setting != dsRemote:
    let merged = database.mergeDaemonRows(daemonDbPath(workDir), daemonRowid)
    added += merged.added
    daemonRowid = merged.lastRowid
  if added > 0:
    daemonBusy()
    daemonNew += added
    turnIcon(3)   # the daemon does not report its fetching, only the new stories (they also end a refresh's 30 s)
    reloadCounts()
    rebuildView()
    recomputeHeat()
  linkAck(event.upTo)

proc takeLog(event: LinkEvent) =
  var urls = initHashSet[string]()
  for feed in feedList: urls.incl feed.url
  logAdd(event.log, proc (line: string): bool = forFeedMatrix(line, urls))

proc takeMode(mode: typeof(LinkEvent().mode)) =
  ## The program fetches itself from now on, or the daemon does.
  if mode == fmBuiltin:
    startRefreshNow(manual = false)
    return
  # the own last fetch's errors are stale; the daemon's come with its next feed info
  database.exec("UPDATE feed SET error = '' WHERE error != ''")
  reloadCounts()

proc takeEvent(event: LinkEvent) =
  feedStatus = event.status
  if event.infoValid: takeDaemonInfo(event.info)
  if event.logValid: takeLog(event)
  if event.modeChanged or event.newData: linkRequestInfo()   # the intervals are known before the settings are opened
  if event.feedsChanged: daemonFeedsArrived(event.feeds)
  if event.modeChanged: takeMode(event.mode)
  if event.newData: takeDaemonStories(event)

proc collectLink*() =
  ## Events of the feedlink thread: which way is active, new stories from the daemon, feed-list changes.
  if not linkBuiltinActive() and epochTime() - lastInfoAsk > 10:   # a feed can fail with no new stories: ask for the daemon's feed state now and then
    lastInfoAsk = epochTime()
    linkRequestInfo()
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    takeEvent(event)
