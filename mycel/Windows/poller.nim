## Worker-Thread: ruft Feeds ab, speichert Artikel, baut Graph-Snapshots und
## fuehrt Befehle der UI aus (Feeds verwalten, Lesereignisse, Einstellungen).
##
## Der Worker besitzt eine eigene DB-Verbindung und kommuniziert mit der UI
## ausschliesslich ueber die `SafeQueue`s (keine geteilten Graph-Daten).
import std/[atomics, monotimes, os, strutils, tables, times]
import aging, db, feeds, graph, layout, queues

type
  PollCmdKind* = enum
    pcPollNow       ## sofort alle Feeds abrufen
    pcReadEvent     ## Leseereignis (Klick/Lesezeit) speichern
    pcAddFeed       ## Feed-URL hinzufuegen
    pcDeleteFeed    ## Feed samt Artikeln loeschen
    pcToggleFeed    ## Feed aktivieren/deaktivieren
    pcSetSettings   ## Schwellen, Verrottung, Polling-Intervall aendern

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

  FeedInfo* = object
    ## Feed-Zeile fuer den Feed-Manager.
    id*: int64
    url*, title*, lastError*: string
    enabled*: bool
    articles*: int

  PollMsgKind* = enum
    pmFeedDone, pmFeedError, pmCycleDone, pmGraph, pmFeeds

  PollMsg* = object
    kind*: PollMsgKind
    feedUrl*: string
    newCount*: int         ## neue Artikel dieses Feeds (pmFeedDone)
    error*: string         ## Fehlertext (pmFeedError)
    graph*: Graph          ## neuer Snapshot samt Layout (pmGraph)
    feeds*: seq[FeedInfo]  ## aktuelle Feed-Liste (pmFeeds)

  PollerCtx* = object
    dbPath*: string
    intervalMin*: int
    rotDays*: int
    params*: GraphParams
    cmds*: ptr SafeQueue[PollCmd]
    msgs*: ptr SafeQueue[PollMsg]
    stop*: ptr Atomic[bool]

  Poller* = object
    thread: Thread[PollerCtx]
    ctx: PollerCtx

proc nowUnix(): int64 = getTime().toUnix

proc storeItems(db: Db, feedId: string, items: seq[FeedItem]): int =
  ## Speichert Artikel (Duplikate per GUID ignoriert); liefert die Zahl neuer.
  db.execScript("BEGIN;")
  try:
    for it in items:
      db.exec("""INSERT OR IGNORE INTO articles
        (feed_id, guid, title, link, summary, published, fetched)
        VALUES (?, ?, ?, ?, ?, ?, ?)""", feedId, it.guid, it.title, it.link,
        it.summary, (if it.published > 0: it.published else: nowUnix()), nowUnix())
      result += db.changes()
    db.execScript("COMMIT;")
  except DbError:
    db.execScript("ROLLBACK;")
    raise

proc pollFeed(db: Db, ctx: PollerCtx, id, url: string) =
  var msg = PollMsg(feedUrl: url)
  try:
    let parsed = parseFeed(fetchUrl(url))
    msg.kind = pmFeedDone
    msg.newCount = storeItems(db, id, parsed.items)
    db.exec("UPDATE feeds SET last_fetch = ?, last_error = NULL, title = COALESCE(NULLIF(title, ''), ?) WHERE id = ?",
      nowUnix(), parsed.title, id)
  except CatchableError as e:
    msg.kind = pmFeedError
    msg.error = e.msg
    try:
      db.exec("UPDATE feeds SET last_error = ? WHERE id = ?", e.msg, id)
    except DbError:
      discard  # DB gesperrt: Fehler wird trotzdem an die UI gemeldet
  ctx.msgs.push msg

proc pollAll(db: Db, ctx: PollerCtx) =
  for row in db.query("SELECT id, url FROM feeds WHERE enabled = 1 ORDER BY id"):
    if ctx.stop[].load: return
    pollFeed(db, ctx, row[0], row[1])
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

proc pushSnapshot(db: Db, ctx: PollerCtx, prev: var PosMap, incremental: bool) =
  ## Laedt die juengsten Artikel, baut Graph, Alterung und Layout und schickt
  ## den Snapshot. Inkrementell (Positionen bekannt) bleibt das Layout ruhig.
  var recs: seq[ArticleRec]
  for r in db.query("""SELECT id, feed_id, title, COALESCE(summary, ''),
      COALESCE(link, ''), COALESCE(published, 0) FROM articles
      ORDER BY published DESC LIMIT 2000"""):
    recs.add ArticleRec(id: parseBiggestInt(r[0]), feedId: parseInt(r[1]),
      title: r[2], summary: r[3], link: r[4], published: parseBiggestInt(r[5]))
  var g = buildGraph(recs, ctx.params, loadAttention(db))
  g.applyAging(nowUnix(), ctx.rotDays)
  let known = prev
  if incremental and prev.len > 0:
    layoutGraph(g, prev, 50, 3.0'f32)
  else:
    layoutGraph(g, prev, 220)
  g.markSprouts(known)
  prev = g.positions()
  ctx.msgs.push PollMsg(kind: pmGraph, graph: g)

proc reportError(ctx: PollerCtx, text: string) =
  ctx.msgs.push PollMsg(kind: pmFeedError, error: text)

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
    pushSnapshot(db, ctx, prev, false)  # vorhandene Artikel sofort anzeigen
    pushFeeds(db, ctx)
  except CatchableError as e:
    ctx.reportError "Graph: " & e.msg
  var next = getMonoTime()
  while not ctx.stop[].load:
    var cmd: PollCmd
    var snapshotDirty = false
    var feedsDirty = false
    while ctx.cmds.tryPop(cmd):
      try:
        case cmd.kind
        of pcPollNow: next = getMonoTime()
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
            next = getMonoTime()  # neuen Feed sofort abrufen
        of pcDeleteFeed:
          db.exec("DELETE FROM feeds WHERE id = ?", cmd.feedId)  # Artikel per CASCADE
          feedsDirty = true
          snapshotDirty = true
        of pcToggleFeed:
          db.exec("UPDATE feeds SET enabled = ? WHERE id = ?", cmd.flag, cmd.feedId)
          feedsDirty = true
        of pcSetSettings:
          ctx.params = cmd.params
          ctx.rotDays = cmd.rotDays
          ctx.intervalMin = max(cmd.intervalMin, 1)
          snapshotDirty = true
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
    if getMonoTime() >= next:
      try:
        pollAll(db, ctx)
        pushSnapshot(db, ctx, prev, true)
        pushFeeds(db, ctx)
      except CatchableError as e:
        ctx.reportError e.msg
      next = getMonoTime() + initDuration(minutes = ctx.intervalMin)
    sleep(100)
  db.close()

proc startPoller*(p: var Poller, dbPath: string, intervalMin, rotDays: int,
    params: GraphParams) =
  ## Startet den Worker-Thread; `p` muss bis `stopPoller` am Leben bleiben.
  p.ctx = PollerCtx(dbPath: dbPath, intervalMin: intervalMin, rotDays: rotDays,
    params: params,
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

proc nextMessage*(p: Poller, msg: var PollMsg): bool =
  ## Holt die naechste Nachricht des Workers (nicht blockierend).
  p.ctx.msgs.tryPop(msg)
