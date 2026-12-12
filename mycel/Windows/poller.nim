## Worker-Thread: ruft Feeds ab, speichert Artikel, baut Graph-Snapshots und
## fuehrt Befehle der UI aus (Feeds verwalten, Lesereignisse, Einstellungen).
##
## Der Worker besitzt eine eigene DB-Verbindung und kommuniziert mit der UI
## ausschliesslich ueber die `SafeQueue`s (keine geteilten Graph-Daten).
import std/[atomics, monotimes, os, sets, strformat, strutils, tables, times]
import aging, config, db, feeds, graph, ingest, layout, log, queues, feedremote
import feedlink, feedadapter
import feedcore/[fetcher, statestore]
from feedcore/feedrules import stripUtmSource
import feedbackend except FeedInfo

type
  PollCmdKind* = enum
    pcPollNow       ## sofort alle Feeds abrufen
    pcReadEvent     ## Leseereignis (Klick/Lesezeit) speichern
    pcAddFeed       ## Feed-URL hinzufuegen
    pcDeleteFeed    ## Feed samt Artikeln loeschen
    pcToggleFeed    ## Feed aktivieren/deaktivieren
    pcSetSettings   ## Schwellen, Verrottung, Polling-Intervall aendern
    pcSetDaemon     ## feeddaemon-Modus (lokal/extern/aus) samt URL und Token aendern

  PollCmd* = object
    kind*: PollCmdKind
    articleId*: int64      ## pcReadEvent
    seconds*: float        ## pcReadEvent: Lesezeit, 0 = reiner Klick
    url*: string           ## pcAddFeed
    feedId*: int64         ## pcDeleteFeed, pcToggleFeed
    flag*: bool            ## pcToggleFeed: neuer Zustand "aktiv"
    params*: GraphParams   ## pcSetSettings
    rotDays*: int          ## pcSetSettings
    intervalMin*: int      ## pcSetSettings
    never*, insecure*: bool  ## pcSetDaemon: Daemon aus; Zertifikatsfehler ignorieren
    token*: string         ## pcSetDaemon (die URL steht in `url`, leer = lokaler Daemon)

  FeedInfo* = object
    ## Feed-Zeile fuer den Feed-Manager.
    id*: int64
    url*, title*, lastError*: string
    enabled*: bool
    articles*: int

  PollMsgKind* = enum
    pmFeedDone, pmFeedError, pmCycleDone, pmGraph, pmFeeds, pmFeedSource

  PollMsg* = object
    kind*: PollMsgKind
    feedUrl*: string
    newCount*: int         ## neue Artikel dieses Feeds (pmFeedDone)
    error*: string         ## Fehlertext (pmFeedError)
    graph*: Graph          ## neuer Snapshot samt Layout (pmGraph)
    feeds*: seq[FeedInfo]  ## aktuelle Feed-Liste (pmFeeds)
    status*: string        ## Quelle der Artikel samt Zustand, z. B. "Daemon: ..." (pmFeedSource)
    notice*: string        ## einmaliger Hinweis, z. B. Wechsel Daemon/eigener Abruf (pmFeedSource)

  PollerCtx* = object
    dbPath*: string
    intervalMin*: int
    rotDays*: int
    params*: GraphParams
    daemonNever*: bool     ## feedDaemon = "never": den feeddaemon nie ansprechen
    remoteUrl*, remoteToken*: string  ## externer Daemon (HTTP); leer = lokaler Daemon ueber die Pipe
    remoteInsecure*: bool  ## dessen nicht vertrauenswuerdiges TLS-Zertifikat akzeptieren
    cmds*: ptr SafeQueue[PollCmd]
    msgs*: ptr SafeQueue[PollMsg]
    stop*: ptr Atomic[bool]

  Poller* = object
    thread: Thread[PollerCtx]
    ctx: PollerCtx

type OwnFetch = object
  ## Eigener Abruf ueber feedcore/fetcher: Zeitplan, Backoff und Validatoren (ETag/Last-Modified) je Feed liegen in
  ## `states` (feedstate.json neben der DB). Ein Zyklus ist asynchron: `startOwnFetch`, dann `finishOwnFetch`.
  states: Table[string, FeedState]
  ids: Table[string, string]     ## Feed-URL -> feeds.id des laufenden Zyklus
  running: bool

proc statePath(): string = appDataDir() / "feedstate.json"

proc startOwnFetch(db: Db, ctx: PollerCtx, fetch: var OwnFetch, bypassSchedule: bool) =
  ## Startet einen Abruf aller aktivierten Feeds; was laut Zeitplan nicht faellig ist, uebergeht der Fetcher selbst.
  if fetch.running: return
  var urls: seq[string]
  fetch.ids.clear()
  for row in db.query("SELECT id, url FROM feeds WHERE enabled = 1 ORDER BY id"):
    urls.add row[1]
    fetch.ids[row[1]] = row[0]
  let policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 200, maxAgeSeconds: 0, bypassSchedule: bypassSchedule,
    bypassDisabled: bypassSchedule, notFoundThreshold: DefaultNotFoundThreshold,
    baseIntervalSec: max(ctx.intervalMin, 1) * 60, userAgent: "MyzelReader/0.1", maxWorkers: 6, jitterPercent: 10)
  fetch.running = fetchAllAsync(urls, fetch.states, initHashSet[string](), policy)

proc finishOwnFetch(db: Db, ctx: PollerCtx, fetch: var OwnFetch, results: seq[FeedResult]) =
  ## Verbucht das Ergebnis eines Zyklus: Artikel speichern (`storeItems`, wie beim Daemon), je Feed Meldung an die UI.
  fetch.running = false
  for fetchResult in results:
    fetch.states[fetchResult.url] = fetchResult.newState
    let id = fetch.ids.getOrDefault(fetchResult.url)
    if id.len == 0: continue            # Feed inzwischen geloescht
    var msg = PollMsg(feedUrl: fetchResult.url)
    try:
      if fetchResult.ok:
        msg.kind = pmFeedDone
        if fetchResult.notModified:
          db.exec("UPDATE feeds SET last_fetch = ?, last_error = NULL WHERE id = ?", nowUnix(), id)
        else:
          let parsed = toParsed(fetchResult.items)
          msg.newCount = storeItems(db, id, parsed.items)
          db.exec("UPDATE feeds SET last_fetch = ?, last_error = NULL, title = COALESCE(NULLIF(title, ''), ?) WHERE id = ?",
            nowUnix(), parsed.title, id)
      else:
        msg.kind = pmFeedError
        msg.error = fetchResult.error
        db.exec("UPDATE feeds SET last_error = ? WHERE id = ?", fetchResult.error, id)
    except CatchableError as e:
      msg.kind = pmFeedError
      msg.error = e.msg                 # z. B. DB gesperrt: der Fehler geht trotzdem an die UI
    ctx.msgs.push msg
  var urls: seq[string]
  for row in db.query("SELECT url FROM feeds"): urls.add row[0]
  fetch.states = pruneFeedStates(fetch.states, urls)
  saveFeedStates(fetch.states, statePath())
  ctx.msgs.push PollMsg(kind: pmCycleDone)

proc loadAttention(db: Db): Table[int64, float32] =
  ## Duenger je Artikel aus den persistierten Leseereignissen.
  for row in db.query("""SELECT article_id, COUNT(*), COALESCE(SUM(seconds), 0)
      FROM read_events GROUP BY article_id"""):
    result[parseBiggestInt(row[0])] = attentionScore(parseInt(row[1]), parseFloat(row[2]))

proc pushFeeds(db: Db, ctx: PollerCtx) =
  ## Schickt die aktuelle Feed-Liste an die UI.
  var list: seq[FeedInfo]
  for row in db.query("""SELECT f.id, f.url, COALESCE(f.title, ''), f.enabled,
      COALESCE(f.last_error, ''),
      (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id)
      FROM feeds f ORDER BY f.id"""):
    list.add FeedInfo(id: parseBiggestInt(row[0]), url: row[1], title: row[2],
      enabled: row[3] == "1", lastError: row[4], articles: parseInt(row[5]))
  ctx.msgs.push PollMsg(kind: pmFeeds, feeds: list)

proc pushSnapshot(db: Db, ctx: PollerCtx, prev: var PosMap, incremental: bool,
    limit = 2000) =
  ## Laedt die juengsten Artikel, baut Graph, Alterung und Layout und schickt
  ## den Snapshot. Inkrementell (Positionen bekannt) bleibt das Layout ruhig.
  let t0 = getMonoTime()
  var recs: seq[ArticleRec]
  for row in db.query("""SELECT id, feed_id, title, COALESCE(summary, ''),
      COALESCE(link, ''), COALESCE(published, 0) FROM articles
      ORDER BY published DESC LIMIT ?""", $limit):
    recs.add ArticleRec(id: parseBiggestInt(row[0]), feedId: parseInt(row[1]),
      title: row[2], summary: row[3], link: row[4], published: parseBiggestInt(row[5]))
  var graph = buildGraph(recs, ctx.params, loadAttention(db))
  let tBuild = (getMonoTime() - t0).inMilliseconds
  graph.applyAging(nowUnix(), ctx.rotDays)
  let known = prev
  if incremental and prev.len > 0:
    layoutGraph(graph, prev, 50, 3.0'f32, freezeKnown = true)
  else:
    layoutGraph(graph, prev, 220)
  graph.markSprouts(known)
  prev = graph.positions()
  ctx.msgs.push PollMsg(kind: pmGraph, graph: graph)
  logLine(&"Snapshot: {graph.nodes.len} Knoten, Graph {tBuild} ms, gesamt {(getMonoTime() - t0).inMilliseconds} ms")

proc reportError(ctx: PollerCtx, text: string) =
  ctx.msgs.push PollMsg(kind: pmFeedError, error: text)

proc daemonDbPath(): string = appDataDir() / "feeds.db"

proc linkConfig(db: Db, ctx: PollerCtx): LinkConfig =
  ## Der feeddaemon-Link laeuft in einem eigenen Thread; Ereignisse holt der Worker per `linkPoll`
  ## (kein Fenster-Handle: Myzel hat keine Nachrichtenschleife, die darauf wartet).
  let remote = ctx.remoteUrl.len > 0 and not ctx.daemonNever
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: appDataDir(), intervalMinutes: ctx.intervalMin,
    maxAgeDays: 0, feeds: feedEntries(db),
    setting: (if ctx.daemonNever: dsNever elif remote: dsRemote else: dsAuto),
    remoteUrl: ctx.remoteUrl, remoteToken: ctx.remoteToken, remoteInsecure: ctx.remoteInsecure,
    remoteCall: (if remote: feedremote.remoteCall else: nil))

proc handleLinkEvents(db: Db, ctx: PollerCtx, daemonRowid: var int64, next: var MonoTime, bypass: var bool,
    snapshotDirty, feedsDirty: var bool) =
  ## Verarbeitet die Ereignisse des feeddaemon-Links: Status, Feed-Liste, Moduswechsel, neue Artikel.
  while true:
    let (ok, event) = linkPoll()
    if not ok: break
    if event.status.len > 0 or event.notice.len > 0:
      ctx.msgs.push PollMsg(kind: pmFeedSource, status: event.status, notice: event.notice)
    if event.feedsChanged and adoptDaemonFeeds(db, event.feeds):
      feedsDirty = true
    if event.modeChanged and event.mode == fmBuiltin:
      next = getMonoTime()          # Daemon weg: der eigene Abruf uebernimmt sofort
      bypass = true
    if event.newData:
      var rows = event.articles        # externer Daemon (und unter Linux jeder): die Artikel kommen mit dem Ereignis
      when defined(windows):
        if ctx.remoteUrl.len == 0 or ctx.daemonNever:   # der lokale Windows-Daemon liefert in seine feeds.db
          let (local, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
          rows = local
          daemonRowid = last
      let added = ingestDaemonRows(db, rows)
      linkAck(event.upTo)              # erst nach dem Commit: sonst gingen Zeilen verloren
      ctx.msgs.push PollMsg(kind: pmFeedDone, newCount: added)
      snapshotDirty = true
      feedsDirty = true

proc pollerMain(ctx: PollerCtx) {.thread.} =
  var ctx = ctx  # Einstellungen sind zur Laufzeit aenderbar
  var db: Db
  try:
    db = openDb(ctx.dbPath)
  except DbError as e:
    ctx.reportError e.msg
    return
  var prev: PosMap
  try:
    # Erst ein kleiner Graph (Aehnlichkeit/Layout wachsen quadratisch), damit sofort etwas
    # zu sehen ist; danach der volle Bestand.
    pushSnapshot(db, ctx, prev, false, limit = 300)
    pushSnapshot(db, ctx, prev, true)
    pushFeeds(db, ctx)
  except CatchableError as e:
    ctx.reportError "Graph: " & e.msg
  var next = getMonoTime()
  var bypass = true                 # der naechste Abruf ignoriert den Zeitplan (Start, manuell, neuer Feed, Moduswechsel)
  var own = OwnFetch(states: loadFeedStates(statePath()))
  var daemonRowid = 0'i64
  {.cast(gcsafe).}:
    startLink(linkConfig(db, ctx))
  while not ctx.stop[].load:
    var cmd: PollCmd
    var snapshotDirty = false
    var feedsDirty = false
    var feedListChanged = false     # Feed-Liste per Befehl geaendert: dem Daemon mitteilen
    while ctx.cmds.tryPop(cmd):
      try:
        case cmd.kind
        of pcPollNow:
          next = getMonoTime()
          bypass = true
          {.cast(gcsafe).}:
            if not linkBuiltinActive(): linkRefresh()
        of pcReadEvent:
          db.exec("INSERT INTO read_events (article_id, ts, seconds) VALUES (?, ?, ?)",
            cmd.articleId, nowUnix(), $cmd.seconds)
          snapshotDirty = true
        of pcAddFeed:
          let url = stripUtmSource(cmd.url.strip())
          if not (url.startsWith("http://") or url.startsWith("https://")) or
              url.len < 12:
            ctx.reportError "Ungueltige Feed-URL (http:// oder https://): " & url
          else:
            db.exec("INSERT OR IGNORE INTO feeds (url, title) VALUES (?, '')", url)
            feedsDirty = true
            feedListChanged = true
            next = getMonoTime()  # neuen Feed sofort abrufen
            bypass = true
        of pcDeleteFeed:
          db.exec("DELETE FROM feeds WHERE id = ?", cmd.feedId)  # Artikel per CASCADE
          feedsDirty = true
          feedListChanged = true
          snapshotDirty = true
        of pcToggleFeed:
          db.exec("UPDATE feeds SET enabled = ? WHERE id = ?", cmd.flag, cmd.feedId)
          feedsDirty = true
          feedListChanged = true
        of pcSetDaemon:
          ctx.daemonNever = cmd.never
          ctx.remoteUrl = cmd.url
          ctx.remoteToken = cmd.token
          ctx.remoteInsecure = cmd.insecure
          {.cast(gcsafe).}:
            restartLink(linkConfig(db, ctx))
          next = getMonoTime()        # Link entscheidet neu; danach holt der passende Weg die Artikel
          bypass = true
        of pcSetSettings:
          ctx.params = cmd.params
          ctx.rotDays = cmd.rotDays
          let interval = max(cmd.intervalMin, 1)
          if interval != ctx.intervalMin:
            ctx.intervalMin = interval
            {.cast(gcsafe).}:
              restartLink(linkConfig(db, ctx))   # der Daemon bekommt das neue Intervall
          snapshotDirty = true
      except CatchableError as e:
        ctx.reportError e.msg
    {.cast(gcsafe).}:
      try:
        if feedListChanged: linkSetFeeds(feedEntries(db))
        handleLinkEvents(db, ctx, daemonRowid, next, bypass, snapshotDirty, feedsDirty)
      except CatchableError as e:
        ctx.reportError e.msg
    if snapshotDirty:
      try:
        pushSnapshot(db, ctx, prev, true)
      except CatchableError as e:
        ctx.reportError "Graph: " & e.msg
    if feedsDirty or snapshotDirty:
      try: pushFeeds(db, ctx)
      except CatchableError as e: ctx.reportError e.msg
    if own.running:
      {.cast(gcsafe).}:
        let (ready, results) = pollResults()
        if ready:
          try:
            finishOwnFetch(db, ctx, own, results)
            pushSnapshot(db, ctx, prev, true)
            pushFeeds(db, ctx)
          except CatchableError as e:
            own.running = false
            ctx.reportError e.msg
    elif getMonoTime() >= next:
      # Eigener Abruf nur, wenn kein Daemon liefert (oder der Link noch nicht entschieden hat).
      var ownActive = false
      {.cast(gcsafe).}:
        ownActive = linkBuiltinActive()
      if ownActive:
        {.cast(gcsafe).}:
          try:
            startOwnFetch(db, ctx, own, bypass)
            bypass = false
          except CatchableError as e:
            ctx.reportError e.msg
        next = getMonoTime() + initDuration(minutes = ctx.intervalMin)
      else:
        next = getMonoTime() + initDuration(milliseconds = 500)  # Link entscheidet beim Start
    sleep(100)
  {.cast(gcsafe).}:
    stopLink()
  db.close()

proc startPoller*(poller: var Poller, dbPath: string, intervalMin, rotDays: int,
    params: GraphParams, daemonNever = false, remoteUrl = "", remoteToken = "",
    remoteInsecure = false) =
  ## Startet den Worker-Thread; `p` muss bis `stopPoller` am Leben bleiben.
  poller.ctx = PollerCtx(dbPath: dbPath, intervalMin: intervalMin, rotDays: rotDays,
    params: params, daemonNever: daemonNever, remoteUrl: remoteUrl,
    remoteToken: remoteToken, remoteInsecure: remoteInsecure,
    cmds: newSharedQueue[PollCmd](), msgs: newSharedQueue[PollMsg](),
    stop: createShared(Atomic[bool]))
  poller.ctx.stop[].store(false)
  createThread(poller.thread, pollerMain, poller.ctx)

proc stopPoller*(poller: var Poller) =
  ## Beendet den Worker und gibt die geteilten Strukturen frei.
  poller.ctx.stop[].store(true)
  joinThread(poller.thread)
  freeSharedQueue(poller.ctx.cmds)
  freeSharedQueue(poller.ctx.msgs)
  freeShared(poller.ctx.stop)

proc send(poller: Poller, cmd: PollCmd) = poller.ctx.cmds.push cmd

proc pollNow*(poller: Poller) = poller.send PollCmd(kind: pcPollNow)

proc recordRead*(poller: Poller, articleId: int64, seconds: float) =
  ## Meldet ein Leseereignis (Klick: seconds = 0) an den Worker.
  poller.send PollCmd(kind: pcReadEvent, articleId: articleId, seconds: seconds)

proc addFeed*(poller: Poller, url: string) = poller.send PollCmd(kind: pcAddFeed, url: url)

proc deleteFeed*(poller: Poller, id: int64) = poller.send PollCmd(kind: pcDeleteFeed, feedId: id)

proc setFeedEnabled*(poller: Poller, id: int64, enabled: bool) =
  poller.send PollCmd(kind: pcToggleFeed, feedId: id, flag: enabled)

proc applySettings*(poller: Poller, params: GraphParams, rotDays, intervalMin: int) =
  ## Uebernimmt geaenderte Einstellungen im Worker und baut den Graphen neu.
  poller.send PollCmd(kind: pcSetSettings, params: params, rotDays: rotDays,
    intervalMin: intervalMin)

proc setDaemon*(poller: Poller, never: bool, url, token: string, insecure: bool) =
  ## Wechselt den feeddaemon-Modus im Link (lokal: `url` leer, extern: URL und Token, aus: `never`).
  poller.send PollCmd(kind: pcSetDaemon, never: never, url: url, token: token, insecure: insecure)

proc nextMessage*(poller: Poller, msg: var PollMsg): bool =
  ## Holt die naechste Nachricht des Workers (nicht blockierend).
  poller.ctx.msgs.tryPop(msg)
