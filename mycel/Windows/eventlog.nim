## Ereignisprotokoll fuer das Debug-Fenster: neue Schlagzeilen, verrottende Themen und
## anderes Wichtiges. Rein (keine UI); `diffSnapshots` vergleicht zwei Graph-Snapshots.
import std/[sets, tables]
import aging, graph

type
  EventKind* = enum
    evNew       ## neue Schlagzeile
    evRot       ## Thema/Artikel verblasst, verrottet oder wird kompostiert
    evInfo      ## sonstiges (Snapshot, Suche, Belebung ...)
    evError     ## Fehler

  LogEntry* = object
    stamp*: string        ## Uhrzeit "HH:MM:SS"
    kind*: EventKind
    text*: string

  EventLog* = object
    entries*: seq[LogEntry]   ## aelteste zuerst

const MaxLogEntries* = 500

proc add*(log: var EventLog, stamp: string, kind: EventKind, text: string) =
  ## Haengt einen Eintrag an; aelteste fallen weg.
  log.entries.add LogEntry(stamp: stamp, kind: kind, text: text)
  if log.entries.len > MaxLogEntries:
    log.entries = log.entries[log.entries.len - MaxLogEntries .. ^1]

func stateName(state: AgeState): string =
  case state
  of asAlive: "lebendig"
  of asFading: "verblasst"
  of asRotting: "verrottet"
  of asComposted: "kompostiert"

func topic(graph: Graph, cluster: Cluster): string =
  graph.nodes[cluster.newest].title & " (" & $cluster.members.len & " Artikel)"

proc diffSnapshots*(old, cur: Graph, maxNew = 15): seq[tuple[kind: EventKind, text: string]] =
  ## Ereignisse zwischen zwei Snapshots: neue Schlagzeilen (hoechstens `maxNew`, neueste
  ## zuerst) und Zustandswechsel der Verrottung je Thema bzw. Einzelartikel.
  var oldIds = initHashSet[int64]()
  var oldSingle = initTable[int64, AgeState]()
  var oldCluster = initTable[int64, AgeState]()
  for n in old.nodes:
    oldIds.incl n.id
    if n.cluster < 0: oldSingle[n.id] = ageState(n.rot)
  for cluster in old.clusters: oldCluster[cluster.key] = ageState(cluster.rot)

  var fresh: seq[int]
  for i in countdown(cur.nodes.high, 0):   # Knoten sind nach Zeit aufsteigend sortiert
    if cur.nodes[i].id notin oldIds: fresh.add i
  for k, i in fresh:
    if k >= maxNew: break
    result.add (kind: evNew, text: "Neu: " & cur.nodes[i].title)
  if fresh.len > maxNew:
    result.add (kind: evNew, text: "... und " & $(fresh.len - maxNew) & " weitere neue Artikel")

  proc report(result: var seq[tuple[kind: EventKind, text: string]], before, after: AgeState,
      what: string) =
    if after > before:
      result.add (kind: evRot, text: "Verrottung: " & what & " ist " & stateName(after))
    elif after < before:
      result.add (kind: evInfo, text: "Belebt: " & what & " ist wieder " & stateName(after))

  for cluster in cur.clusters:
    if cluster.key in oldCluster:
      result.report(oldCluster[cluster.key], ageState(cluster.rot), topic(cur, cluster))
  for n in cur.nodes:
    if n.cluster < 0 and n.id in oldSingle:
      result.report(oldSingle[n.id], ageState(n.rot), n.title)
