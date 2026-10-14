## Worker-Thread: ruft Feeds ab, speichert Artikel, baut Graph-Snapshots und
## fuehrt Befehle der UI aus (Feeds verwalten, Lesereignisse, Einstellungen).
##
## Der Worker besitzt eine eigene DB-Verbindung und kommuniziert mit der UI
## ausschliesslich ueber die `SafeQueue`s (keine geteilten Graph-Daten).
import std/[atomics, monotimes, os, sets, strformat, strutils, tables, times]
import aging, config, db, feeds, graph, ingest, layout, log, queues, remotedaemon
import feedlink, feedadapter
import feedcore/[fetcher, statestore]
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

proc startOwnFetch(db: Db, ctx: PollerCtx, f: var OwnFetch, bypassSchedule: bool) =
  ## Startet einen Abruf aller aktivierten Feeds; was laut Zeitplan nicht faellig ist, uebergeht der Fetcher selbst.
  if f.running: return
  var urls: seq[string]
  f.ids.clear()
  for row in db.query("SELECT id, url FROM feeds WHERE enabled = 1 ORDER BY id"):
    urls.add row[1]
    f.ids[row[1]] = row[0]
  let policy = FetchPolicy(timeoutSec: 15, maxItemsPerFeed: 200, maxAgeSeconds: 0, bypassSchedule: bypassSchedule,
    bypassDisabled: bypassSchedule, notFoundThreshold: DefaultNotFoundThreshold,
    baseIntervalSec: max(ctx.intervalMin, 1) * 60, userAgent: "MyzelReader/0.1", maxWorkers: 6, jitterPercent: 10)
  f.running = fetchAllAsync(urls, f.states, initHashSet[string](), policy)

proc finishOwnFetch(db: Db, ctx: PollerCtx, f: var OwnFetch, results: seq[FeedResult]) =
  ## Verbucht das Ergebnis eines Zyklus: Artikel speichern (`storeItems`, wie beim Daemon), je Feed Meldung an die UI.
  f.running = false
  for r in results:
    f.states[r.url] = r.newState
    let id = f.ids.getOrDefault(r.url)
    if id.len == 0: continue            # Feed inzwischen geloescht
    var msg = PollMsg(feedUrl: r.url)
    try:
      if r.ok:
        msg.kind = pmFeedDone
        if r.notModified:
          db.exec("UPDATE feeds SET last_fetch = ?, last_error = NULL WHERE id = ?", nowUnix(), id)
        else:
          let parsed = toParsed(r.items)
          msg.newCount = storeItems(db, id, parsed.items)
          db.exec("UPDATE feeds SET last_fetch = ?, last_error = NULL, title = COALESCE(NULLIF(title, ''), ?) WHERE id = ?",
            nowUnix(), parsed.title, id)
      else:
        msg.kind = pmFeedError
        msg.error = r.error
        db.exec("UPDATE feeds SET last_error = ? WHERE id = ?", r.error, id)
    except CatchableError as e:
      msg.kind = pmFeedError
      msg.error = e.msg                 # z. B. DB gesperrt: der Fehler geht trotzdem an die UI
    ctx.msgs.push msg
  var urls: seq[string]
  for row in db.query("SELECT url FROM feeds"): urls.add row[0]
  f.states = pruneFeedStates(f.states, urls)
  saveFeedStates(f.states, statePath())
  ctx.msgs.push PollMsg(kind: pmCycleDone)

proc loadAttention(db: Db): Table[int64, float32] =
  ## Duenger je Artikel aus den persistierten Leseereignissen.
  for r in db.query("""SELECT article_id, COUNT(*), COALESCE(SUM(seconds), 0)
      FROM read_events GROUP BY article_id"""):
    result[parseBiggestInt(r[0])] = attentionScore(parseInt(r[1]), parseFloat(r[2]))

proc pushFeeds(db: Db, ctx: PollerCtx) =
  ## Schickt die aktuelle Feed-Liste an die UI.
  var list: seq[FeedInfo]
  for r in db.query("""SELECT f.id, f.url, COALESCE(f.title, ''), f.enabled,
      COALESCE(f.last_error, ''),
      (SELECT COUNT(*) FROM articles a WHERE a.feed_id = f.id)
      FROM feeds f ORDER BY f.id"""):
    list.add FeedInfo(id: parseBiggestInt(r[0]), url: r[1], title: r[2],
      enabled: r[3] == "1", lastError: r[4], articles: parseInt(r[5]))
  ctx.msgs.push PollMsg(kind: pmFeeds, feeds: list)

proc pushSnapshot(db: Db, ctx: PollerCtx, prev: var PosMap, incremental: bool,
    limit = 2000) =
  ## Laedt die juengsten Artikel, baut Graph, Alterung und Layout und schickt
  ## den Snapshot. Inkrementell (Positionen bekannt) bleibt das Layout ruhig.
  let t0 = getMonoTime()
  var recs: seq[ArticleRec]
  for r in db.query("""SELECT id, feed_id, title, COALESCE(summary, ''),
      COALESCE(link, ''), COALESCE(published, 0) FROM articles
      ORDER BY published DESC LIMIT ?""", $limit):
    recs.add ArticleRec(id: parseBiggestInt(r[0]), feedId: parseInt(r[1]),
      title: r[2], summary: r[3], link: r[4], published: parseBiggestInt(r[5]))
  var g = buildGraph(recs, ctx.params, loadAttention(db))
  let tBuild = (getMonoTime() - t0).inMilliseconds
  g.applyAging(nowUnix(), ctx.rotDays)
  let known = prev
  if incremental and prev.len > 0:
    layoutGraph(g, prev, 50, 3.0'f32, freezeKnown = true)
  else:
    layoutGraph(g, prev, 220)
  g.markSprouts(known)
  prev = g.positions()
  ctx.msgs.push PollMsg(kind: pmGraph, graph: g)
  logLine(&"Snapshot: {g.nodes.len} Knoten, Graph {tBuild} ms, gesamt {(getMonoTime() - t0).inMilliseconds} ms")

proc reportError(ctx: PollerCtx, text: string) =
  ctx.msgs.push PollMsg(kind: pmFeedError, error: text)

proc daemonDbPath(): string = appDataDir() / "feeds.db"

proc linkConfig(db: Db, ctx: PollerCtx): LinkConfig =
  ## Der feeddaemon-Link laeuft in einem eigenen Thread; Ereignisse holt der Worker per `linkPoll`
  ## (kein Fenster-Handle: Myzel hat keine Nachrichtenschleife, die darauf wartet).
  let remote = ctx.remoteUrl.len > 0 and not ctx.daemonNever
  LinkConfig(appId: DaemonAppId, workDir: appDataDir(), intervalMinutes: ctx.intervalMin,
    maxAgeDays: 0, feeds: feedEntries(db),
    setting: (if ctx.daemonNever: dsNever elif remote: dsRemote else: dsAuto),
    remoteUrl: ctx.remoteUrl, remoteToken: ctx.remoteToken, remoteInsecure: ctx.remoteInsecure,
    remoteCall: (if remote: remotedaemon.remoteCall else: nil))

proc handleLinkEvents(db: Db, ctx: PollerCtx, daemonRowid: var int64, next: var MonoTime, bypass: var bool,
    snapshotDirty, feedsDirty: var bool) =
  ## Verarbeitet die Ereignisse des feeddaemon-Links: Status, Feed-Liste, Moduswechsel, neue Artikel.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    if ev.status.len > 0 or ev.notice.len > 0:
      ctx.msgs.push PollMsg(kind: pmFeedSource, status: ev.status, notice: ev.notice)
    if ev.feedsChanged and adoptDaemonFeeds(db, ev.feeds):
      feedsDirty = true
    if ev.modeChanged and ev.mode == fmBuiltin:
      next = getMonoTime()          # Daemon weg: der eigene Abruf uebernimmt sofort
      bypass = true
    if ev.newData:
      var rows = ev.articles        # externer Daemon: die Artikel kommen mit dem Ereignis
      if ctx.remoteUrl.len == 0 or ctx.daemonNever:
        let (local, last) = drainDaemonRows(daemonDbPath(), daemonRowid)
        rows = local
        daemonRowid = last
      let added = ingestDaemonRows(db, rows)
      linkAck(ev.upTo)              # erst nach dem Commit: sonst gingen Zeilen verloren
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
          let url = cmd.url.strip()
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

proc startPoller*(p: var Poller, dbPath: string, intervalMin, rotDays: int,
    params: GraphParams, daemonNever = false, remoteUrl = "", remoteToken = "",
    remoteInsecure = false) =
  ## Startet den Worker-Thread; `p` muss bis `stopPoller` am Leben bleiben.
  p.ctx = PollerCtx(dbPath: dbPath, intervalMin: intervalMin, rotDays: rotDays,
    params: params, daemonNever: daemonNever, remoteUrl: remoteUrl,
    remoteToken: remoteToken, remoteInsecure: remoteInsecure,
    cmds: newSharedQueue[PollCmd](), msgs: newSharedQueue[PollMsg](),
    stop: createShared(Atomic[bool]))
  p.ctx.stop[].store(false)
  createThread(p.thread, pollerMain, p.ctx)

proc stopPoller*(p: var Poller) =
  ## Beendet den Worker und gibt die geteilten Strukturen frei.
  p.ctx.stop[].store(true)
  joinThread(p.thread)
  freeSharedQueue(p.ctx.cmds)
  freeSharedQueue(p.ctx.msgs)
  freeShared(p.ctx.stop)

proc send(p: Poller, cmd: PollCmd) = p.ctx.cmds.push cmd

proc pollNow*(p: Poller) = p.send PollCmd(kind: pcPollNow)

proc recordRead*(p: Poller, articleId: int64, seconds: float) =
  ## Meldet ein Leseereignis (Klick: seconds = 0) an den Worker.
  p.send PollCmd(kind: pcReadEvent, articleId: articleId, seconds: seconds)

proc addFeed*(p: Poller, url: string) = p.send PollCmd(kind: pcAddFeed, url: url)

proc deleteFeed*(p: Poller, id: int64) = p.send PollCmd(kind: pcDeleteFeed, feedId: id)

proc setFeedEnabled*(p: Poller, id: int64, enabled: bool) =
  p.send PollCmd(kind: pcToggleFeed, feedId: id, flag: enabled)

proc applySettings*(p: Poller, params: GraphParams, rotDays, intervalMin: int) =
  ## Uebernimmt geaenderte Einstellungen im Worker und baut den Graphen neu.
  p.send PollCmd(kind: pcSetSettings, params: params, rotDays: rotDays,
    intervalMin: intervalMin)

proc setDaemon*(p: Poller, never: bool, url, token: string, insecure: bool) =
  ## Wechselt den feeddaemon-Modus im Link (lokal: `url` leer, extern: URL und Token, aus: `never`).
  p.send PollCmd(kind: pcSetDaemon, never: never, url: url, token: token, insecure: insecure)

proc nextMessage*(p: Poller, msg: var PollMsg): bool =
  ## Holt die naechste Nachricht des Workers (nicht blockierend).
  p.ctx.msgs.tryPop(msg)
