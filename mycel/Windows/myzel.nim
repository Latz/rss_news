## Myzel-Reader: Einstiegspunkt.
##
## Fenster + Direct2D-Rendering des Pilznetzes, Zoom/Pan, SQLite und Feed-Abruf
## im Worker-Thread, UI-Panels (Feeds, Einstellungen, Story) und Suche, die das
## Netz nur fuer die Treffer neu waechst (Subnetz-Modus).
import std/[algorithm, math, monotimes, os, sequtils, strformat, strutils, tables, times, unicode]
import winim/lean
import anim, config, db, defaults, eventlog, glass, graph, layout, log, poller, scene, searchwork, synth, textfield, textutil
import aging
import feedpair
from remotedaemon import remoteCall
from ingest import DaemonAppId
import render/[fruitbody, hypha, node, uipanel]
import win32/[com, d2d, dwrite, window]

proc coInitializeEx(reserved: pointer, flags: uint32): int32
  {.stdcall, dynlib: "ole32.dll", importc: "CoInitializeEx".}
proc coUninitialize() {.stdcall, dynlib: "ole32.dll", importc: "CoUninitialize".}

const
  Soil = rgba(0.078, 0.090, 0.059)          # Waldboden
  ZoomPerNotch = 1.15'f32
  HoverRadiusDip = 14.0'f32
  SproutSeconds = 1.4'f32
  RotRate = 0.9'f32           # Annaeherungsrate der angezeigten Verrottung
  FocusDimAlpha = 0.38'f32    # Staerke der Abdunklung bei Hover/Auswahl
  FocusDimRate = 7.0'f32      # Ein-/Ausblendgeschwindigkeit der Abdunklung
  MinDwellSeconds = 2.0       # kuerzere Verweildauer zaehlt nicht als Lesezeit
  SearchDebounce = 0.3'f32    # Sekunden nach der letzten Eingabe bis zur Suche
  CamRate = 5.0'f32           # Geschwindigkeit der Kamerafahrt
  SearchMaxRot = 0.45'f32     # Suchtreffer "erwachen": nie staerker verrottet
  FruitFitMinZoom = 1.5'f32   ## Klick auf einen Fruchtkoerper: Cluster mindestens so stark einpassen
  FocusZoom = 3.0'f32  ## Mindest-Zoom nach Klick auf einen Knoten
  ToastSeconds = 6.0'f32

type
  AppState = object
    cfg: Config
    cam, camGoal: Camera
    camMoving: bool
    base: Graph                 # voller Graph (Worker-Snapshot)
    graph: Graph                # angezeigter Graph (base oder Such-Subnetz)
    ghosts: seq[tuple[x, y: float32]]  # Nicht-Treffer im Suchmodus
    searchApplied: string
    events: EventLog            # Debug-Protokoll (Schlagzeilen, Verrottung, Sonstiges)
    searcher: Searcher          # Hintergrund-Thread fuer das Treffer-Netz
    searchGen: int              # neueste Auftrags-Generation; aeltere Ergebnisse verfallen
    searchOld: Table[int64, tuple[x, y: float32]]  # Positionen der Treffer vor der Suche
    searchGhosts: seq[tuple[x, y: float32]]        # Nicht-Treffer, gilt fuer den Auftrag
    searchFit: bool             # Kamera nach der Suche auf das Ergebnis fahren
    searchDirtyAt: float32      # <0: keine Eingabe ausstehend
    hyphae: Hyphae
    hyphaCache: HyphaCache
    labels: LabelCache
    ui: Ui
    feeds: seq[FeedInfo]
    haveSnapshot: bool
    focusDim: float32           # 0..1, blendet die Abdunklung sanft ein und aus
    snapshots: int              # Anzahl empfangener Snapshots (der erste ist die kleine Vorschau)
    status: string
    feedSource: string          # Quelle der Artikel (Daemon oder eigener Abruf)
    newArticles: int
    recentNew: seq[(float, int)]  # (Unix-Zeit, neue Artikel) je Abruf, fuer die Stundenanzeige
    lastError: string
    showDebug: bool
    showHelp: bool
    visibleNodes: int
    hover: int
    fps: float
    time: float32               # Animationszeit in Sekunden
    sproutT: float32            # gemeinsamer Spross-Fortschritt 0..1
    sprouting: bool
    selectedId: int64           # ausgewaehlter Artikel (0 = keiner)
    selectedIdx: int
    selectedAt: float32
    storyIds: seq[int64]        # Artikel der offenen Story (chronologisch)
    storyHeadline: string
    storyHue: float32
    dragOnUi: bool
    lastClick: string           # Diagnose (F12): was der letzte Klick getroffen hat
    spaceRank: int              # Auto-Zoom: Index in der Cluster-Rangliste
    toast: string               # kurzer Hinweis am unteren Rand
    toastIsError: bool          # Fehler: rot; Hinweis (z. B. Quellenwechsel): neutral
    toastUntil: float32
    synthetic: bool             # Lasttest-Modus (--synthetic=N), ignoriert Worker-Graphen
    cpuMs: float                # CPU-Zeit je Frame ohne VSync-Wartezeit
    stageMs: array[6, float]    # Zeit je Stufe: Faeden, Fruchtkoerper, Knoten, Labels, UI, EndDraw
    presentMs: float
    pairId, pairUrl: string     # laufende Zugangsanfrage beim externen Daemon ("" = keine)
    pairInsecure: bool
    pairNext: float32           # app.time der naechsten Abfrage
    pairStatus: string          # Anzeige im Einstellungs-Panel

# --- Hilfen ---------------------------------------------------------------------

proc findNode(graph: Graph, id: int64): int =
  for i, n in graph.nodes:
    if n.id == id: return i
  -1

proc graphParams(cfg: Config): GraphParams =
  result = defaultParams()
  result.threshold = cfg.simThreshold.float32
  result.windowSec = cfg.windowHours.int64 * 3600

proc sourceName(app: AppState, feedId: int): string =
  for feed in app.feeds:
    if feed.id == feedId.int64:
      return if feed.title.len > 0: feed.title else: hostOf(feed.url)
  "Feed " & $feedId

proc newLastHour(app: var AppState): int =
  let cutoff = epochTime() - 3600
  app.recentNew.keepItIf(it[0] >= cutoff)
  for entry in app.recentNew: result += entry[1]

proc updateStatus(app: var AppState) =
  var active, failing = 0
  for feed in app.feeds:
    if feed.enabled:
      inc active
      if feed.lastError.len > 0: inc failing
  app.status = &"Feeds: {active} aktiv, {failing} Fehler | " &
    &"neue Artikel: {app.newArticles} (letzte Stunde: {app.newLastHour()}) | Knoten: {app.base.nodes.len}"
  if app.feedSource.len > 0: app.status.add " | " & app.feedSource

proc rebuildHyphae(app: var AppState, gfx: Gfx) =
  app.hyphae.destroy()
  app.hyphae = buildHyphae(gfx, app.graph)

proc showError(app: var AppState, text: string) =
  ## Zeigt einen Fehler kurz am unteren Rand und schreibt ihn ins Log.
  app.lastError = text
  app.toast = text
  app.toastIsError = true
  app.toastUntil = app.time + ToastSeconds
  logLine(text)

proc logEvent(app: var AppState, kind: EventKind, text: string) =
  ## Schreibt einen Eintrag ins Debug-Protokoll (Uhrzeit = jetzt).
  app.events.add(now().format("HH:mm:ss"), kind, text)

proc moveCamera(app: var AppState, goal: Camera) =
  app.camGoal = goal
  app.camMoving = true

proc focusNode(app: var AppState, idx: int, viewW, viewH: float32) =
  ## Faehrt die Kamera sanft auf den Knoten und zoomt mindestens auf `FocusZoom`
  ## (damit die Labels lesbar sind); staerkeres Heranzoomen bleibt erhalten.
  let (px, py) = app.graph.nodes[idx].shownPos
  var goal = app.cam
  goal.zoom = clamp(max(app.cam.zoom, FocusZoom), MinZoom, MaxZoom)
  goal.offsetX = viewW / 2 - px * goal.zoom
  goal.offsetY = viewH / 2 - py * goal.zoom
  app.moveCamera(goal)

proc setGlass(app: var AppState, enabled: bool, hwnd: HWND) =
  app.cfg.glass = enabled
  discard enableBlurBehind(hwnd, enabled)
  saveConfig(app.cfg)

proc stepGlass(app: var AppState, notches: float32, hwnd: HWND) =
  ## Strg+Rad: ein Schritt = 0.05; bei ausgeschaltetem Glas schaltet es ein.
  app.cfg.glassAlpha = clamp(round((app.cfg.glassAlpha + notches * 0.05) * 20) / 20, 0.25, 1.0)
  if not app.cfg.glass: app.setGlass(true, hwnd) else: saveConfig(app.cfg)

proc recreateGfx(app: var AppState, gfx: Gfx) =
  ## Baut das Grafikgeraet neu auf; bei Fehlschlag bleibt `gfx.ready` false und die
  ## Hauptschleife versucht es erneut (kein Absturz).
  app.hyphaCache.destroy()   # Offscreen-Bitmap haengt am alten Geraet
  try:
    gfx.recreate()
    logLine("Grafikgeraet neu aufgebaut")
  except GfxError as e:
    app.showError("Grafikgeraet nicht verfuegbar: " & e.msg)

proc refreshSelection(app: var AppState) =
  app.selectedIdx = if app.selectedId != 0: findNode(app.graph, app.selectedId) else: -1

# --- Auswahl, Story ---------------------------------------------------------------

proc endSelection(app: var AppState, worker: Poller) =
  ## Beendet die Auswahl; laengere Verweildauer zaehlt als Lesezeit (Duenger).
  if app.selectedId != 0:
    let dwell = app.time - app.selectedAt
    if dwell >= MinDwellSeconds: worker.recordRead(app.selectedId, dwell.float)
  app.selectedId = 0
  app.selectedIdx = -1

proc selectNode(app: var AppState, worker: Poller, idx: int) =
  app.endSelection(worker)
  app.selectedIdx = idx
  app.selectedId = app.graph.nodes[idx].id
  app.selectedAt = app.time
  worker.recordRead(app.selectedId, 0.0)  # Klick = Duenger

proc openStory(app: var AppState, idx: int) =
  ## Oeffnet das Story-Overlay fuer den Cluster des Knotens (oder den Einzelartikel).
  let n = app.graph.nodes[idx]
  app.storyIds.setLen(0)
  if n.cluster >= 0:
    let cluster = app.graph.clusters[n.cluster]
    var ordered: seq[(int64, int64)]  # (Zeit, Artikel-ID): chronologisch, dann nach ID
    for member in cluster.members: ordered.add (app.graph.nodes[member].published, app.graph.nodes[member].id)
    ordered.sort()
    for (_, id) in ordered: app.storyIds.add id
    app.storyHeadline = app.graph.nodes[cluster.newest].title
    app.storyHue = cluster.clusterHue
  else:
    app.storyIds.add n.id
    app.storyHeadline = n.title
    app.storyHue = 0.1
  app.ui.panel = pkStory
  app.ui.collapsed = false
  app.ui.scroll[pkStory] = 0

proc storyItems(app: AppState): seq[StoryItem] =
  for id in app.storyIds:
    let idx = findNode(app.graph, id)
    if idx < 0: continue
    let n = app.graph.nodes[idx]
    result.add StoryItem(id: n.id, stamp: formatStamp(n.published),
      source: app.sourceName(n.feedId), title: n.title, summary: n.summary,
      link: n.link, rot: n.rotShown)
  if result.len > 0:
    result[0].isFirst = true
    result[^1].isLast = true

# --- Suche (Zuchtkriterium) ---------------------------------------------------------

proc positionsOf(graph: Graph): Table[int64, tuple[x, y: float32]] =
  for n in graph.nodes: result[n.id] = (x: n.x, y: n.y)

proc runSearch(app: var AppState, gfx: Gfx, fitCam: bool) =
  ## Das Netz waechst nur fuer die Treffer neu: Teilgraph aus den passenden
  ## Artikeln, frisch gelayoutet; die Treffer gleiten von ihren alten Positionen
  ## an die neuen, alle anderen bleiben als blasse Sporen im Hintergrund.
  ## Der Aufbau laeuft im Such-Thread; `applySearchResult` uebernimmt das Ergebnis.
  let tokens = queryTokens(app.ui.search.text)
  if tokens.len == 0: return
  app.searchApplied = app.ui.search.text
  var job = SearchJob(params: graphParams(app.cfg), now: getTime().toUnix,
    rotDays: app.cfg.rotDays, maxRot: SearchMaxRot)
  for n in app.base.nodes:
    if n.attention > 0: job.attention[n.id] = n.attention
  job.recs = app.base.toRecs(proc(n: Node): bool =
    matchesQuery((n.title & " " & n.summary).toLower, tokens))
  var matched: Table[int64, bool]
  for record in job.recs: matched[record.id] = true
  app.searchOld = positionsOf(app.base)
  app.searchGhosts.setLen(0)
  for n in app.base.nodes:
    if n.id notin matched: app.searchGhosts.add (x: n.x, y: n.y)
  app.searchFit = app.searchFit or fitCam
  inc app.searchGen
  job.gen = app.searchGen
  app.searcher.submit job

proc applySearchResult(app: var AppState, gfx: Gfx, sub: sink Graph) =
  ## Zeigt das fertige Treffer-Netz (nur fuer die neueste Suche aufgerufen).
  var sub = sub
  for n in sub.nodes.mitems:
    let (oldX, oldY) = app.searchOld.getOrDefault(n.id, (x: n.x, y: n.y))
    n.originX = oldX
    n.originY = oldY
    n.sprout = 0
  app.ghosts = app.searchGhosts
  app.graph = sub
  app.sprouting = sub.nodes.len > 0
  app.sproutT = 0
  app.rebuildHyphae(gfx)
  app.labels.clear()
  app.hover = -1
  app.refreshSelection()
  if app.searchFit: app.moveCamera(fitCamera(sub, gfx.dipWidth, gfx.dipHeight))
  app.searchFit = false
  app.logEvent(evInfo, &"Suche \"{app.searchApplied}\": {sub.nodes.len} Treffer")

proc clearSearch(app: var AppState, gfx: Gfx) =
  ## Zurueck zum vollen Netz: die Knoten gleiten von ihren Suchpositionen zurueck.
  let current = positionsOf(app.graph)
  let wasSearching = app.searchApplied.len > 0
  app.searchApplied = ""
  inc app.searchGen        # noch laufende Suche verwerfen
  app.searchFit = false
  app.ui.search.clear()
  app.searchDirtyAt = -1
  app.ghosts.setLen(0)
  if not wasSearching: return
  app.graph = app.base
  app.sprouting = false
  for n in app.graph.nodes.mitems:
    if n.id in current:
      let position = current[n.id]
      n.originX = position.x
      n.originY = position.y
      n.sprout = 0
      app.sprouting = true
  app.sproutT = 0
  app.rebuildHyphae(gfx)
  app.labels.clear()
  app.hover = -1
  app.refreshSelection()
  app.moveCamera(fitCamera(app.graph, gfx.dipWidth, gfx.dipHeight))

# --- Snapshots / Worker-Nachrichten ---------------------------------------------------

proc applySnapshot(app: var AppState, gfx: Gfx, graph: Graph) =
  ## Uebernimmt einen neuen Graph-Snapshot: angezeigte Verrottung bleibt fuer
  ## bekannte Knoten erhalten, neue Knoten sprossen. Laeuft eine Suche, wird sie
  ## auf dem neuen Graphen wiederholt.
  var shown: Table[int64, float32]
  for n in app.graph.nodes: shown[n.id] = n.rotShown
  # Die ersten beiden Snapshots (Vorschau, voller Bestand) sind keine "Neuigkeiten"
  if app.snapshots >= 2:
    for event in diffSnapshots(app.base, graph): app.logEvent(event.kind, event.text)
  app.logEvent(evInfo, &"Snapshot {app.snapshots + 1}: {graph.nodes.len} Artikel, {graph.clusters.len} Themen")
  app.base = graph
  if app.searchApplied.len > 0:
    app.runSearch(gfx, false)
  else:
    app.graph = graph
    app.sprouting = false
    for n in app.graph.nodes.mitems:
      if n.id in shown: n.rotShown = shown[n.id]
      if n.sprout < 1.0'f32: app.sprouting = true
    if app.sprouting: app.sproutT = 0
    app.rebuildHyphae(gfx)
    app.labels.clear()
    app.hover = -1
    app.refreshSelection()
  if not app.haveSnapshot and graph.nodes.len > 0:
    app.cam = fitCamera(graph, gfx.dipWidth, gfx.dipHeight)
    app.camMoving = false
    app.haveSnapshot = true
  inc app.snapshots
  if app.snapshots == 2 and graph.nodes.len > 0 and app.searchApplied.len == 0:
    app.moveCamera(fitCamera(graph, gfx.dipWidth, gfx.dipHeight))   # voller Bestand statt Vorschau

proc applyPollMessage(app: var AppState, gfx: Gfx, msg: PollMsg) =
  case msg.kind
  of pmFeedDone:
    app.newArticles += msg.newCount
    if msg.newCount > 0: app.logEvent(evInfo, &"{msg.feedUrl}: {msg.newCount} neue Artikel")
    if msg.newCount > 0: app.recentNew.add (epochTime(), msg.newCount)
  of pmFeedError:
    app.logEvent(evError, msg.error)
    app.showError(msg.error)
  of pmCycleDone:
    discard
  of pmFeeds:
    app.feeds = msg.feeds
  of pmFeedSource:
    app.feedSource = msg.status.split(" · ")[0]   # nur die Quelle, der Rest sprengt die Zeile
    if msg.notice.len > 0:
      app.toast = msg.notice
      app.toastIsError = false
      app.toastUntil = app.time + ToastSeconds
      app.logEvent(evInfo, msg.notice)
      logLine(msg.notice)
  of pmGraph:
    if not app.synthetic: app.applySnapshot(gfx, msg.graph)
  app.updateStatus()

proc advanceAnimation(app: var AppState, gfx: Gfx, deltaSeconds: float32) =
  ## Schreitet Spross-, Verrottungs-, Puls- und Kameraanimation voran.
  app.time += deltaSeconds
  app.focusDim = approach(app.focusDim,
    if app.selectedIdx >= 0 or app.hover >= 0: 1.0'f32 else: 0.0'f32, FocusDimRate, deltaSeconds)
  if app.sprouting:
    app.sproutT = min(app.sproutT + deltaSeconds / SproutSeconds, 1.0'f32)
    for n in app.graph.nodes.mitems:
      if n.sprout < 1.0'f32: n.sprout = app.sproutT
    if app.sproutT >= 1.0'f32:
      app.sprouting = false
      app.rebuildHyphae(gfx)  # Faeden wandern aus der Spross- in ihre Stufen-Geometrie
  for n in app.graph.nodes.mitems:
    if n.rotShown != n.rot:
      n.rotShown = approach(n.rotShown, n.rot, RotRate, deltaSeconds)
      if abs(n.rotShown - n.rot) < 0.002'f32: n.rotShown = n.rot
  if app.camMoving:
    app.cam.zoom = approach(app.cam.zoom, app.camGoal.zoom, CamRate, deltaSeconds)
    app.cam.offsetX = approach(app.cam.offsetX, app.camGoal.offsetX, CamRate, deltaSeconds)
    app.cam.offsetY = approach(app.cam.offsetY, app.camGoal.offsetY, CamRate, deltaSeconds)
    if abs(app.cam.zoom - app.camGoal.zoom) < 0.001'f32 and
        abs(app.cam.offsetX - app.camGoal.offsetX) < 0.3'f32 and
        abs(app.cam.offsetY - app.camGoal.offsetY) < 0.3'f32:
      app.cam = app.camGoal
      app.camMoving = false

# --- Eingabe -------------------------------------------------------------------------

func daemonMode(cfg: Config): int =
  case cfg.feedDaemon
  of "remote": 1
  of "never": 2
  else: 0

proc applyDaemon(app: var AppState, worker: Poller, warn = true) =
  ## Speichert die Daemon-Einstellungen und teilt sie dem Worker mit.
  app.cfg.daemonUrl = app.ui.daemonUrl.text.strip()
  app.cfg.daemonToken = app.ui.daemonToken.text.strip()
  if warn and app.cfg.feedDaemon == "remote" and app.cfg.daemonUrl.len == 0:
    app.showError("Externer Daemon: Adresse fehlt, es wird der lokale Daemon genutzt")
  try:
    saveConfig(app.cfg)
  except CatchableError as e:
    app.showError("Einstellungen nicht gespeichert: " & e.msg)
  let remote = app.cfg.feedDaemon == "remote"
  worker.setDaemon(app.cfg.feedDaemon == "never", (if remote: app.cfg.daemonUrl else: ""),
    app.cfg.daemonToken, app.cfg.daemonInsecure)

proc startPairing(app: var AppState) =
  ## "Zugang anfragen": der Daemon nennt einen Code, auf dem Server erlaubt man ihn, pollPairing holt den Token.
  let url = app.ui.daemonUrl.text.strip()
  if url.len == 0:
    app.pairStatus = "Erst die Adresse des externen Daemons eintragen."
    return
  let started = pairStart(remoteCall, url, app.cfg.daemonInsecure, DaemonAppId, getEnv("COMPUTERNAME"))
  if started.error.len > 0:
    app.pairStatus = "Anfrage fehlgeschlagen: " & started.error
    return
  (app.pairId, app.pairUrl, app.pairInsecure) = (started.requestId, url, app.cfg.daemonInsecure)
  app.pairNext = app.time + 2
  app.pairStatus = "Code " & started.code & ": auf dem Server erlauben (feeddaemonctl). Warte ..."

proc pollPairing(app: var AppState, worker: Poller) =
  # shortcut: fragt im UI-Thread ab (im LAN wenige ms), ein haengender Server stockt die Animation bis zum HTTP-Timeout
  if app.pairId.len == 0 or app.time < app.pairNext: return
  app.pairNext = app.time + 2
  let check = pairCheck(remoteCall, app.pairUrl, app.pairInsecure, app.pairId)
  if check.state in ["pending", "error"]: return
  app.pairId = ""
  case check.state
  of "approved":
    app.ui.daemonToken.setText(check.token)
    app.cfg.feedDaemon = "remote"
    app.applyDaemon(worker)   # speichert und verbindet
    app.pairStatus = "Zugang erteilt, verbunden."
  of "denied": app.pairStatus = "Die Anfrage wurde auf dem Server abgelehnt."
  else: app.pairStatus = "Die Anfrage ist abgelaufen. Bitte erneut anfragen."

proc changeSetting(app: var AppState, worker: Poller, which, dir: int) =
  if which >= 4:
    if which == 4:
      let mode = (app.cfg.daemonMode + dir + 3) mod 3
      app.cfg.feedDaemon = ["auto", "remote", "never"][mode]
    else:
      app.cfg.daemonInsecure = not app.cfg.daemonInsecure
    app.applyDaemon(worker, warn = false)   # die Adresse wird erst bei "Uebernehmen" verlangt
    return
  case which
  of 0: app.cfg.simThreshold = clamp(round((app.cfg.simThreshold + dir.float * 0.05) * 100) / 100, 0.10, 0.60)
  of 1: app.cfg.windowHours = clamp(app.cfg.windowHours + dir * 12, 12, 336)
  of 2: app.cfg.rotDays = clamp(app.cfg.rotDays + dir, 1, 60)
  of 3:
    let step = if app.cfg.pollIntervalMin < 30 or (dir < 0 and app.cfg.pollIntervalMin <= 30): 5 else: 15
    app.cfg.pollIntervalMin = clamp(app.cfg.pollIntervalMin + dir * step, 5, 240)
  else: discard
  try:
    saveConfig(app.cfg)
  except CatchableError as e:
    app.showError("Einstellungen nicht gespeichert: " & e.msg)
  worker.applySettings(graphParams(app.cfg), app.cfg.rotDays, app.cfg.pollIntervalMin)

proc togglePanel(app: var AppState, kind: PanelKind) =
  if app.ui.panel == kind:
    app.ui.panel = pkNone
  else:
    app.ui.panel = kind
    app.ui.collapsed = false

proc perform(app: var AppState, gfx: Gfx, worker: Poller, action: Action) =
  case action.kind
  of akNone: discard
  of akToolFeeds: app.togglePanel(pkFeeds)
  of akToolSettings: app.togglePanel(pkSettings)
  of akFocusSearch: app.ui.focus = fcSearch
  of akClearSearch: app.clearSearch(gfx)
  of akFocusFeedUrl: app.ui.focus = fcFeedUrl
  of akFocusDaemonUrl: app.ui.focus = fcDaemonUrl
  of akFocusDaemonToken: app.ui.focus = fcDaemonToken
  of akApplyDaemon:
    app.ui.focus = fcNone
    app.applyDaemon(worker)
  of akRequestAccess:
    app.ui.focus = fcNone
    app.startPairing()
  of akAddFeed:
    if app.ui.feedUrl.text.strip().len > 0:
      worker.addFeed(app.ui.feedUrl.text)
      app.ui.feedUrl.clear()
  of akFeedToggle: worker.setFeedEnabled(action.arg.int64, action.arg2 != 0)
  of akFeedDelete: worker.deleteFeed(action.arg.int64)
  of akSetting: app.changeSetting(worker, action.arg, action.arg2)
  of akStorySelect:
    let idx = findNode(app.graph, app.storyIds[action.arg])
    if idx >= 0: app.selectNode(worker, idx)
  of akStoryOpen:
    let idx = findNode(app.graph, app.storyIds[action.arg])
    if idx >= 0:
      openUrl(app.graph.nodes[idx].link)
      worker.recordRead(app.graph.nodes[idx].id, 0.0)
  of akClosePanel:
    if app.ui.panel == pkStory: app.endSelection(worker)
    app.ui.panel = pkNone
  of akCollapse: app.ui.collapsed = not app.ui.collapsed
  of akOpenDebug:
    app.ui.panel = pkDebug
    app.ui.collapsed = false

proc handleTextInput(app: var AppState, gfx: Gfx, worker: Poller) =
  ## Tastatureingabe fuer das fokussierte Textfeld (Suche oder Feed-URL).
  let isSearch = app.ui.focus == fcSearch
  let isDaemon = app.ui.focus in {fcDaemonUrl, fcDaemonToken}
  let fieldPtr = case app.ui.focus
    of fcSearch: addr app.ui.search
    of fcDaemonUrl: addr app.ui.daemonUrl
    of fcDaemonToken: addr app.ui.daemonToken
    else: addr app.ui.feedUrl
  template field: untyped = fieldPtr[]
  var changed = false
  if input.text.len > 0:
    field.insert(input.text)
    changed = true
  for k in input.keys:
    case k.vk
    of VK_BACK: field.backspace(); changed = true
    of VK_DELETE: field.deleteForward(); changed = true
    of VK_LEFT: field.moveLeft()
    of VK_RIGHT: field.moveRight()
    of VK_HOME: field.home()
    of VK_END: field.endOfLine()
    of ord('V'):
      if k.ctrl:
        field.insert(clipboardText())
        changed = true
    of VK_RETURN:
      if isSearch:
        app.searchDirtyAt = 0  # sofort suchen
      elif isDaemon:
        app.perform(gfx, worker, Action(kind: akApplyDaemon))
      else:
        app.perform(gfx, worker, Action(kind: akAddFeed))
    of VK_ESCAPE:
      app.ui.focus = fcNone
    else: discard
  if changed and isSearch: app.searchDirtyAt = app.time

type CaptionButton = enum cbNone, cbMinimize, cbMaximize, cbClose

proc captionButtonAt(x, y, viewW: float32): CaptionButton =
  ## Welcher Fensterknopf liegt unter dem DIP-Punkt (x, y)?
  if y < 0 or y >= TitleBarDip: return cbNone
  let i = int((x - (viewW - 3 * CaptionButtonDip)) / CaptionButtonDip)
  if x < viewW - 3 * CaptionButtonDip or i > 2: cbNone else: [cbMinimize, cbMaximize, cbClose][i]

proc updateInput(app: var AppState, gfx: Gfx, worker: Poller) =
  let toDip = 96.0'f32 / input.dpi
  let mx = input.mouseX.float32 * toDip
  let my = input.mouseY.float32 * toDip
  app.ui.beginFrame(mx, my, app.time)

  # Mausrad: ueber UI scrollen, sonst zoomen
  if input.wheelNotches != 0:
    let wx = input.wheelX.float32 * toDip
    let wy = input.wheelY.float32 * toDip
    if app.ui.panel != pkNone and app.ui.overUi(wx, wy):
      app.ui.scrollBy(input.wheelNotches)
    elif GetKeyState(VK_CONTROL) < 0:
      app.stepGlass(input.wheelNotches, input.hwnd)   # Strg+Rad: Glasstaerke
    else:
      app.cam = app.cam.zoomAt(pow(ZoomPerNotch, input.wheelNotches), wx, wy)
      app.camMoving = false
  if input.pressed:
    app.dragOnUi = app.ui.overUi(input.pressX.float32 * toDip, input.pressY.float32 * toDip)
  if (input.dragDx != 0 or input.dragDy != 0) and not app.dragOnUi:
    app.cam = app.cam.pan(input.dragDx.float32 * toDip, input.dragDy.float32 * toDip)
    app.camMoving = false

  # Tastatur: fokussiertes Textfeld hat Vorrang vor Shortcuts
  let typing = app.ui.focus != fcNone
  if typing:
    app.handleTextInput(gfx, worker)
  else:
    for k in input.keys:
      case k.vk
      of VK_F12: app.showDebug = not app.showDebug
      of VK_F1, ord('H'): app.showHelp = not app.showHelp
      of ord('G'): app.setGlass(not app.cfg.glass, input.hwnd)
      of VK_SPACE:
        # Auto-Zoom auf den aktivsten Cluster; weiteres Leertaste-Druecken wandert
        # durch die Rangliste, nach dem letzten Cluster zurueck zur Uebersicht
        let ranked = rankedClusters(app.graph)
        if ranked.len == 0 or app.spaceRank >= ranked.len:
          app.spaceRank = 0
          app.moveCamera(fitCamera(app.graph, gfx.dipWidth, gfx.dipHeight))
        else:
          app.moveCamera(fitCluster(app.graph, ranked[app.spaceRank], gfx.dipWidth,
            gfx.dipHeight))
          inc app.spaceRank
      of VK_HOME:
        app.spaceRank = 0
        app.moveCamera(fitCamera(app.graph, gfx.dipWidth, gfx.dipHeight))
      of VK_F11:
        if app.showDebug:  # Debug: Geraeteverlust simulieren (D2DERR_RECREATE_TARGET-Pfad)
          logLine("Debug: Grafikgeraet wird neu aufgebaut")
          app.recreateGfx(gfx)
          app.toast = "Grafikgeraet neu aufgebaut"
          app.toastIsError = false
          app.toastUntil = app.time + 2
      of ord('F'): app.togglePanel(pkFeeds)
      of ord('S'): app.ui.focus = fcSearch
      of VK_ESCAPE:
        if app.showHelp: app.showHelp = false
        elif app.ui.panel != pkNone:
          if app.ui.panel == pkStory: app.endSelection(worker)
          app.ui.panel = pkNone
        elif app.searchApplied.len > 0: app.clearSearch(gfx)
        else: app.endSelection(worker)
      else: discard

  # Suche nach kurzer Eingabepause
  if app.searchDirtyAt >= 0 and app.time - app.searchDirtyAt >= SearchDebounce:
    app.searchDirtyAt = -1
    if queryTokens(app.ui.search.text).len == 0:
      app.clearSearch(gfx)
    elif app.ui.search.text != app.searchApplied:
      app.runSearch(gfx, true)

  # Hover (nicht ueber UI)
  app.hover = if app.ui.overUi(mx, my): -1
    else: nearestNode(app.graph, app.cam, mx, my, HoverRadiusDip)

  # Die Hilfe schliesst mit dem ersten Klick (der Klick selbst bleibt wirkungslos)
  if input.clicked and app.showHelp:
    app.showHelp = false
    input.clicked = false

  # Klicks: UI zuerst, dann Welt
  if input.clicked:
    let cx = input.clickX.float32 * toDip
    let cy = input.clickY.float32 * toDip
    let cap = captionButtonAt(cx, cy, gfx.dipWidth)
    if cap != cbNone:
      case cap
      # Per Nachricht statt ShowWindow: dessen WM_SIZE kaeme mitten im Frame und das
      # Resize-Flag ginge in `beginFrame` verloren (Grafik bliebe auf alter Groesse)
      of cbMinimize: PostMessageW(input.hwnd, WM_SYSCOMMAND, SC_MINIMIZE, 0)
      of cbMaximize:
        PostMessageW(input.hwnd, WM_SYSCOMMAND,
          if IsZoomed(input.hwnd) != 0: SC_RESTORE else: SC_MAXIMIZE, 0)
      of cbClose: PostMessageW(input.hwnd, WM_CLOSE, 0, 0)
      of cbNone: discard
      return
    let act = app.ui.hit(cx, cy)
    let nearest = nearestNode(app.graph, app.cam, cx, cy, 100000)
    var nearestDist = -1.0
    if nearest >= 0:
      let (px, py) = app.graph.nodes[nearest].shownPos
      let (sx, sy) = app.cam.worldToScreen(px, py)
      nearestDist = sqrt((sx - cx) * (sx - cx) + (sy - cy) * (sy - cy))
    app.lastClick = &"Klick ({cx.int},{cy.int}) DIP, naechster Knoten {nearestDist:.0f} DIP"
    if act.kind != akNone:
      app.lastClick &= " -> UI-Aktion"
      app.perform(gfx, worker, act)
    elif app.ui.overUi(cx, cy):
      app.lastClick &= " -> Panel/Toolbar (leer)"
    else:
      app.ui.focus = fcNone
      let hit = nearestNode(app.graph, app.cam, cx, cy, HoverRadiusDip)
      if hit >= 0:
        app.lastClick &= " -> Knoten"
        app.selectNode(worker, hit)
        app.openStory(hit)
        app.focusNode(hit, gfx.dipWidth, gfx.dipHeight)
      else:
        # Fruchtkoerper unter dem Klick?
        let fruit = fruitAt(app.graph, app.cam, cx, cy)
        if fruit >= 0:
          app.lastClick &= " -> Fruchtkoerper"
          let newest = app.graph.clusters[fruit].newest.int
          app.selectNode(worker, newest)
          app.openStory(newest)
          app.moveCamera(fitCluster(app.graph, fruit, gfx.dipWidth, gfx.dipHeight,
            FruitFitMinZoom))   # ganzen Cluster zentrieren und heranzoomen
        else:
          app.lastClick &= &" -> leer (kein Knoten im Radius {HoverRadiusDip.int} DIP)"
          app.endSelection(worker)
          if app.ui.panel == pkStory: app.ui.panel = pkNone

# --- Zeichnen ------------------------------------------------------------------------

proc drawTitleBar(app: AppState, gfx: Gfx, small: Com, w: float32, hover: CaptionButton) =
  ## Eigene Titelleiste im Glas: Name links, Minimieren/Maximieren/Schliessen rechts.
  gfx.setColor(rgba(0.075, 0.085, 0.060))   # deckend, kein Glas in der Titelleiste
  gfx.fillRect(RectF(left: 0, top: 0, right: w, bottom: TitleBarDip))
  gfx.setColor(rgba(1, 1, 1, 0.08))
  gfx.fillRect(RectF(left: 0, top: TitleBarDip - 1, right: w, bottom: TitleBarDip))
  gfx.setColor(rgba(0.82, 0.74, 0.58, 0.9))
  gfx.drawText("Myzel-Reader", small, RectF(left: 14, top: 6, right: 300, bottom: TitleBarDip))
  let maximized = IsZoomed(input.hwnd) != 0
  for button in [cbMinimize, cbMaximize, cbClose]:
    let x0 = w - (4 - button.ord).float32 * CaptionButtonDip
    let caption = RectF(left: x0, top: 0, right: x0 + CaptionButtonDip, bottom: TitleBarDip)
    if hover == button:
      gfx.setColor(if button == cbClose: rgba(0.90, 0.25, 0.22, 0.85) else: rgba(1, 1, 1, 0.12))
      gfx.fillRect(caption)
    gfx.setColor(rgba(0.92, 0.88, 0.76, 0.95))
    let cx = x0 + CaptionButtonDip / 2
    let cy = TitleBarDip / 2
    case button
    of cbMinimize:
      gfx.fillRect(RectF(left: cx - 5, top: cy, right: cx + 5, bottom: cy + 1))
    of cbMaximize:
      if maximized:
        gfx.strokeRect(RectF(left: cx - 5, top: cy - 3, right: cx + 3, bottom: cy + 5))
        gfx.strokeRect(RectF(left: cx - 3, top: cy - 5, right: cx + 5, bottom: cy + 3))
      else:
        gfx.strokeRect(RectF(left: cx - 5, top: cy - 5, right: cx + 5, bottom: cy + 5))
    of cbClose:
      for sign in [1'f32, -1'f32]:
        let diagonal = 0.70710678'f32   # 45 Grad
        gfx.setTransform(Matrix3x2(m11: diagonal, m12: sign * diagonal, m21: -sign * diagonal, m22: diagonal, dx: cx, dy: cy))
        gfx.fillRect(RectF(left: -7, top: -0.6, right: 7, bottom: 0.6))
      gfx.setTransform(IdentityMatrix)
    of cbNone: discard
  # Glasrand und Glanzkante des Fensters
  gfx.setColor(rgba(1, 1, 1, 0.16))
  let caption = if maximized: 0'f32 else: CornerRadiusDip
  let h = gfx.dipHeight
  if caption == 0:
    gfx.strokeRect(RectF(left: 0.5, top: 0.5, right: w - 0.5, bottom: h - 0.5))
  else:
    # Rundrum-Kontur aus Geraden und Viertelkreis-Beziers
    let k = caption * 0.5523'f32
    let (x0, y0, x1, y1) = (0.5'f32, 0.5'f32, w - 0.5'f32, h - 0.5'f32)
    var path = gfx.newPath()
    path.beginFigure(x0 + caption, y0)
    path.bezierTo(x0 + caption, y0, x1 - caption, y0, x1 - caption, y0)
    path.bezierTo(x1 - caption + k, y0, x1, y0 + caption - k, x1, y0 + caption)
    path.bezierTo(x1, y0 + caption, x1, y1 - caption, x1, y1 - caption)
    path.bezierTo(x1, y1 - caption + k, x1 - caption + k, y1, x1 - caption, y1)
    path.bezierTo(x1 - caption, y1, x0 + caption, y1, x0 + caption, y1)
    path.bezierTo(x0 + caption - k, y1, x0, y1 - caption + k, x0, y1 - caption)
    path.bezierTo(x0, y1 - caption, x0, y0 + caption, x0, y0 + caption)
    path.bezierTo(x0, y0 + caption - k, x0 + caption - k, y0, x0 + caption, y0)
    path.endFigure()
    var geo = path.finish()
    gfx.drawGeometry(geo, 1.0)
    comRelease(geo)

proc render(app: var AppState, gfx: Gfx, dwrite: DWrite, hud, small: Com,
    fonts: LabelFonts) =
  app.hyphaCache.updateCache(app.hyphae, gfx, app.cam, app.sproutT)
  gfx.beginDraw()
  # Glas: Toenung mit Alpha (vormultipliziert), das DWM blurt dahinter; ohne Glas deckend
  let alpha = if app.cfg.glass: app.cfg.glassAlpha.float32 else: 1.0'f32
  gfx.clear(rgba(Soil.r * alpha, Soil.g * alpha, Soil.b * alpha, alpha))
  let w = gfx.dipWidth
  let h = gfx.dipHeight

  gfx.setTransform(Matrix3x2(m11: app.cam.zoom, m22: app.cam.zoom,
    dx: app.cam.offsetX, dy: app.cam.offsetY))
  # Nicht-Treffer der Suche: blasse Sporen
  if app.ghosts.len > 0:
    gfx.setColor(rgba(0.70, 0.62, 0.48, 0.14))
    for graph in app.ghosts:
      if app.cam.visibleAt(graph.x, graph.y, 2, w, h):
        gfx.fillEllipse(graph.x, graph.y, 1.6'f32, 1.6'f32)
  var stamp = getMonoTime()
  proc lap(app: var AppState, stage: int, stamp: var MonoTime) =
    let now = getMonoTime()
    app.stageMs[stage] = app.stageMs[stage] * 0.9 + (now - stamp).inNanoseconds.float / 1e6 * 0.1
    stamp = now
  app.hyphaCache.drawCached(gfx)
  gfx.setTransform(Matrix3x2(m11: app.cam.zoom, m22: app.cam.zoom,
    dx: app.cam.offsetX, dy: app.cam.offsetY))
  app.lap(0, stamp)
  drawFruitBodies(gfx, app.graph, app.cam, w, h, app.time)
  app.lap(1, stamp)
  app.visibleNodes = drawNodes(gfx, app.graph, app.cam, w, h, app.selectedIdx)
  app.lap(2, stamp)
  # Fokus (Auswahl, sonst Hover): Rest abdunkeln, Faeden und Nachbarn hell darueber
  let focus = if app.selectedIdx >= 0: app.selectedIdx else: app.hover
  var nbrs: seq[int]
  if focus >= 0 and focus < app.graph.nodes.len:
    var weights: seq[(float32, int)]
    for edge in app.graph.edges:
      if edge.a == focus.int32: weights.add (edge.weight, edge.b.int)
      elif edge.b == focus.int32: weights.add (edge.weight, edge.a.int)
    weights.sort(proc(alpha, b: (float32, int)): int = cmp(b[0], alpha[0]))
    for (_, i) in weights: nbrs.add i
    gfx.setTransform(IdentityMatrix)
    gfx.setColor(rgba(0.03, 0.035, 0.02, FocusDimAlpha * app.focusDim))
    gfx.fillRect(RectF(left: 0, top: 0, right: w, bottom: h))
    gfx.setTransform(Matrix3x2(m11: app.cam.zoom, m22: app.cam.zoom,
      dx: app.cam.offsetX, dy: app.cam.offsetY))
    drawFocusEdges(gfx, app.graph, focus, app.cam.zoom)
    drawFocusNodes(gfx, app.graph, focus, nbrs)
  drawLabels(gfx, dwrite, fonts, app.labels, app.graph, app.cam, w, h,
    if focus < app.graph.nodes.len: focus else: -1, nbrs)
  app.lap(3, stamp)

  # Bildschirm-Overlay
  gfx.setTransform(IdentityMatrix)
  gfx.setColor(rgba(0, 0, 0, 0.35))
  gfx.fillRect(RectF(left: 12, top: TitleBarDip + 8, right: 628, bottom: TitleBarDip + 72))
  gfx.setColor(rgba(0.82, 0.74, 0.58))
  gfx.drawText("Myzel-Reader  ·  F1 Hilfe", hud, RectF(left: 20, top: TitleBarDip + 12, right: 380, bottom: TitleBarDip + 40))
  gfx.setColor(rgba(0.70, 0.66, 0.55))
  gfx.drawText(app.status, small, RectF(left: 20, top: TitleBarDip + 42, right: 620, bottom: TitleBarDip + 66))

  # Leerer Graph: Hinweis mitten im Fenster, sonst wirkt der Start wie ein haengendes Fenster
  if app.graph.nodes.len == 0 and app.searchApplied.len == 0:
    gfx.setColor(rgba(0.82, 0.74, 0.58))
    gfx.drawText(if app.haveSnapshot: "Keine Artikel im Zeitfenster" else: "Artikel werden geladen ...",
      hud, RectF(left: max(20'f32, w / 2 - 150), top: h / 2 - 14, right: w - 20, bottom: h / 2 + 14))
    gfx.setColor(rgba(0.70, 0.66, 0.55))
    gfx.drawText("Feeds werden abgerufen, der Graph baut sich auf.", small,
      RectF(left: max(20'f32, w / 2 - 150), top: h / 2 + 16, right: w - 20, bottom: h / 2 + 40))

  # Titelleiste mit Fensterknoepfen
  app.drawTitleBar(gfx, small, w,
    captionButtonAt(input.mouseX.float32 * 96 / input.dpi, input.mouseY.float32 * 96 / input.dpi, w))

  # UI: Toolbar und Panel
  var info = ""
  if app.searchApplied.len > 0:
    info = &"{app.graph.nodes.len} Treffer von {app.base.nodes.len} Artikeln"
    if app.graph.nodes.len == 0: info = "Keine Treffer"
  app.ui.drawToolbar(w, info)
  if app.ui.panel != pkNone:
    let panel = panelRect(w, h, app.ui.collapsed)
    case app.ui.panel
    of pkFeeds: app.ui.drawFeedsPanel(panel, app.feeds)
    of pkSettings:
      app.ui.drawSettingsPanel(panel, SettingsView(threshold: app.cfg.simThreshold,
        windowHours: app.cfg.windowHours, rotDays: app.cfg.rotDays,
        intervalMin: app.cfg.pollIntervalMin, daemonMode: app.cfg.daemonMode,
        daemonInsecure: app.cfg.daemonInsecure, daemonSource: app.feedSource, pairStatus: app.pairStatus))
    of pkStory:
      app.ui.drawStoryPanel(panel, app.storyItems, app.selectedId, app.storyHue,
        app.storyHeadline)
    of pkDebug: app.ui.drawDebugPanel(panel, app.events)
    of pkNone: discard

  let shown = if app.selectedIdx >= 0: app.selectedIdx else: app.hover
  if shown >= 0 and app.ui.panel != pkStory:
    let n = app.graph.nodes[shown]
    gfx.setColor(rgba(0, 0, 0, 0.55))
    gfx.fillRect(RectF(left: 12, top: h - 42, right: w - 12, bottom: h - 12))
    gfx.setColor(rgba(0.95, 0.90, 0.78))
    gfx.drawText(n.title, small, RectF(left: 20, top: h - 38, right: w - 20, bottom: h - 14))

  if app.showDebug:
    gfx.setColor(rgba(0, 0, 0, 0.45))
    gfx.fillRect(RectF(left: 12, top: TitleBarDip + 80, right: 392, bottom: TitleBarDip + 248))
    gfx.setColor(rgba(0.60, 0.85, 0.60))
    gfx.drawText(&"{app.fps.int} FPS | CPU {app.cpuMs:.1f} ms | Draw-Calls: {gfx.drawCalls}",
      small, RectF(left: 20, top: TitleBarDip + 84, right: 384, bottom: TitleBarDip + 106))
    gfx.drawText(&"Faeden {app.stageMs[0]:.1f} Frucht {app.stageMs[1]:.1f} Knoten {app.stageMs[2]:.1f} " &
      &"Labels {app.stageMs[3]:.1f} UI {app.stageMs[4]:.1f} End {app.stageMs[5]:.1f} ms | " &
      &"{app.visibleNodes}/{app.graph.nodes.len} sichtbar | Zoom {app.cam.zoom:.2f} | DPI {input.dpi.int}", small,
      RectF(left: 20, top: TitleBarDip + 106, right: 384, bottom: TitleBarDip + 128))
    if app.lastClick.len > 0:
      gfx.drawText(app.lastClick, small, RectF(left: 20, top: TitleBarDip + 152, right: 384, bottom: TitleBarDip + 192))
    if app.lastError.len > 0:
      gfx.setColor(rgba(0.90, 0.55, 0.50))
      gfx.drawText("Fehler: " & app.lastError, small,
        RectF(left: 20, top: TitleBarDip + 194, right: 384, bottom: TitleBarDip + 244))

  if app.showHelp:
    gfx.setColor(rgba(0.02, 0.03, 0.02, 0.92))
    gfx.fillRect(RectF(left: w / 2 - 280, top: h / 2 - 170, right: w / 2 + 280, bottom: h / 2 + 170))
    gfx.setColor(rgba(0.95, 0.90, 0.78))
    gfx.drawText("So liest du die Nachrichten", hud, RectF(left: w / 2 - 260, top: h / 2 - 160, right: w / 2 + 260, bottom: h / 2 - 130))
    gfx.setColor(rgba(0.82, 0.78, 0.66))
    const helpLines = ["Jeder Punkt ist ein Artikel. Linien verbinden Artikel zum selben Thema.",
      "Ein leuchtender Klumpen ist ein Thema mit vielen Artikeln: heller = aktueller.",
      "Braun und blass: zu dem Thema kam lange nichts Neues.", "",
      "1. Leertaste druecken: springt zum wichtigsten Thema, nochmal: zum naechsten.",
      "2. Auf einen Punkt oder Klumpen klicken: Zusammenfassung und Link zum Artikel.",
      "3. Mausrad zoomt, Maus halten und ziehen verschiebt, Home zeigt alles.", "",
      "S: Suche   F: Feeds verwalten   F1: diese Hilfe wieder oeffnen",
      "Klick oder Esc schliesst dieses Fenster."]
    for i, line in helpLines:
      gfx.drawText(line, small, RectF(left: w / 2 - 260, top: h / 2 - 120 + i.float32 * 27,
        right: w / 2 + 260, bottom: h / 2 - 96 + i.float32 * 27))

  # Hinweis oder Fehler (auch ohne Debug-Overlay sichtbar)
  if app.time < app.toastUntil and app.toast.len > 0:
    let textWidth = min(w - 40, 720'f32)
    gfx.setColor(if app.toastIsError: rgba(0.20, 0.07, 0.05, 0.88) else: rgba(0.06, 0.08, 0.07, 0.88))
    gfx.fillRect(RectF(left: (w - textWidth) / 2, top: h - 92, right: (w + textWidth) / 2, bottom: h - 56))
    gfx.setColor(if app.toastIsError: rgba(0.98, 0.76, 0.70) else: rgba(0.88, 0.84, 0.72))
    gfx.drawText(app.toast, small, RectF(left: (w - textWidth) / 2 + 10, top: h - 86,
      right: (w + textWidth) / 2 - 10, bottom: h - 58))

  app.lap(4, stamp)
  let drawResult = gfx.endDraw()
  app.lap(5, stamp)
  if drawResult == RecreateTarget:
    logLine("D2DERR_RECREATE_TARGET: Geraeteressourcen werden neu aufgebaut")
    app.recreateGfx(gfx)
    return
  check(drawResult, "EndDraw")
  let presentStart = getMonoTime()
  let phr = gfx.present()
  app.presentMs = (getMonoTime() - presentStart).inNanoseconds.float / 1e6
  if phr == DeviceRemoved or phr == DeviceReset:
    logLine("DXGI Geraet verloren (HRESULT " & toHex(phr.int, 8) & "): neu aufbauen")
    app.recreateGfx(gfx)
  else:
    check(phr, "Present")

proc run() =
  discard coInitializeEx(nil, 2'u32)  # COINIT_APARTMENTTHREADED
  defer: coUninitialize()

  let cfg = loadConfig()
  let database = openDb(dbPath())
  database.migrate()
  seedDefaultFeeds(database)
  database.close()

  let hwnd = createMainWindow("Myzel-Reader", 1280, 800)
  var dwrite = newDWrite()
  defer: destroy(dwrite)
  var hudFmt = dwrite.textFormat("Segoe UI", 18, WeightSemiBold)
  var smallFmt = dwrite.textFormat("Segoe UI", 14)
  var fonts = LabelFonts(node: dwrite.textFormat("Segoe UI", 12),
    fruit: dwrite.textFormat("Segoe UI", 15, WeightSemiBold))
  defer:
    comRelease(hudFmt)
    comRelease(smallFmt)
    comRelease(fonts.node)
    comRelease(fonts.fruit)

  useDarkTitleBar(hwnd)
  discard enableBlurBehind(hwnd, cfg.glass)
  let gfx = newGfx(cast[pointer](hwnd), input.widthPx, input.heightPx, input.dpi)
  defer: gfx.destroy()

  var app = AppState(cfg: cfg, showHelp: true, status: "Graph wird aufgebaut ...",
    labels: newLabelCache(), hover: -1, selectedIdx: -1, searchDirtyAt: -1,
    ui: newUi(gfx, dwrite))
  app.cam = initCamera(gfx.dipWidth, gfx.dipHeight)
  app.ui.daemonUrl.setText(cfg.daemonUrl)
  app.ui.daemonToken.setText(cfg.daemonToken)
  defer:
    app.ui.destroy()
    app.labels.clear()
    app.hyphaCache.destroy()
    app.hyphae.destroy()

  app.logEvent(evInfo, "Protokoll gestartet")
  app.searcher.startSearcher()
  defer: app.searcher.stopSearcher()

  var worker: Poller
  worker.startPoller(dbPath(), cfg.pollIntervalMin, cfg.rotDays, graphParams(cfg),
    daemonNever = cfg.feedDaemon == "never",
    remoteUrl = if cfg.feedDaemon == "remote": cfg.daemonUrl else: "",
    remoteToken = cfg.daemonToken, remoteInsecure = cfg.daemonInsecure)
  defer: worker.stopPoller()

  # Lasttest: `myzel.exe --synthetic=2000` ersetzt die Daten durch synthetische Artikel
  for arg in commandLineParams():
    if arg.startsWith("--synthetic="):
      let n = try: parseInt(arg.split('=')[1]) except ValueError: 2000
      app.synthetic = true
      let t0 = getMonoTime()
      var graph = buildGraph(syntheticArticles(n, nowUnix = getTime().toUnix), graphParams(cfg))
      graph.applyAging(getTime().toUnix, cfg.rotDays)
      layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 220)
      logLine(&"Synthetisch: {graph.nodes.len} Knoten, {graph.edges.len} Kanten, " &
        &"{graph.clusters.len} Cluster in {(getMonoTime() - t0).inMilliseconds} ms")
      app.applySnapshot(gfx, graph)

  var last = getMonoTime()
  var fpsFrames = 0
  var fpsClock = 0.0
  while not input.quit:
    pumpMessages()
    if input.quit: break
    if input.minimized:
      sleep(50)
      continue

    let now = getMonoTime()
    let deltaSeconds = (now - last).inNanoseconds.float / 1e9
    last = now
    fpsFrames.inc
    fpsClock += deltaSeconds
    if fpsClock >= 0.5:
      app.fps = fpsFrames.float / fpsClock
      fpsFrames = 0
      fpsClock = 0

    if input.resized:
      gfx.resize(input.widthPx, input.heightPx, input.dpi)
    if not gfx.ready:
      # Geraet verloren: nach kurzer Pause erneut versuchen, statt abzustuerzen
      sleep(250)
      app.recreateGfx(gfx)
      continue
    var found: SearchDone
    while app.searcher.nextDone(found):
      if found.gen == app.searchGen and app.searchApplied.len > 0:
        app.applySearchResult(gfx, found.graph)
    var msg: PollMsg
    while worker.nextMessage(msg):
      app.applyPollMessage(gfx, msg)
    let frameStart = getMonoTime()
    app.advanceAnimation(gfx, deltaSeconds.float32)
    app.updateInput(gfx, worker)
    app.pollPairing(worker)
    beginFrame()
    render(app, gfx, dwrite, hudFmt, smallFmt, fonts)
    let busy = (getMonoTime() - frameStart).inNanoseconds.float / 1e6 - app.presentMs
    app.cpuMs = app.cpuMs * 0.9 + max(busy, 0.0) * 0.1  # geglaettet

try:
  run()
except CatchableError as e:
  MessageBoxW(0, newWideCString("Fehler: " & e.msg), newWideCString("Myzel-Reader"),
    MB_OK or MB_ICONERROR)
  quit(1)
