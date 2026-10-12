## Graph-Aufbau: Artikel -> Knoten, Aehnlichkeit -> Kanten, DBSCAN -> Cluster.
##
## Der Graph ist ein reiner Wert (keine Referenzen); er wird im Worker gebaut und
## als Snapshot an die UI gereicht.
import std/[algorithm, math, strutils, tables, unicode]
import anim, cluster, edgetypes, par, similarity
export edgetypes

type
  ArticleRec* = object
    ## Eingabe fuer den Graph-Aufbau (aus der Datenbank).
    id*: int64
    feedId*: int
    title*, summary*, link*: string
    published*: int64

  Node* = object
    id*: int64                 ## Artikel-ID
    feedId*: int
    title*, link*, summary*: string
    published*: int64
    cluster*: int32            ## Index in `Graph.clusters`, -1 = keiner
    x*, y*: float32            ## Position (Welt), von `layout` gesetzt
    attention*: float32        ## Duenger: Klicks + Lesezeit (aus read_events)
    rot*: float32              ## Verrottung 0..1 (von `aging` gesetzt)
    # Animationszustand, gehoert der UI (wird beim Snapshot-Wechsel uebernommen)
    rotShown*: float32         ## angezeigte Verrottung (gleitet zu `rot`)
    sprout*: float32           ## Spross-Fortschritt 0..1 (1 = ausgewachsen)
    originX*, originY*: float32 ## Startpunkt der Spross-Animation

  Edge* = object
    a*, b*: int32              ## Knoten-Indizes
    kind*: EdgeKind
    weight*: float32           ## Aehnlichkeit 0..1

  Cluster* = object
    key*: int64                ## kleinste Artikel-ID (stabil fuer Farbgebung)
    members*: seq[int32]
    latest*: int64             ## juengste Veroeffentlichung
    newest*: int32             ## Knoten-Index des juengsten Artikels
    cx*, cy*: float32          ## Schwerpunkt (von `layout` gesetzt)
    attention*: float32        ## Summe der Knoten-Aufmerksamkeit
    rot*: float32              ## Verrottung 0..1
    activity*: float32         ## Aktualitaet 0..1 (steuert die Puls-Frequenz)

  Graph* = object
    nodes*: seq[Node]
    edges*: seq[Edge]
    clusters*: seq[Cluster]

  GraphParams* = object
    threshold*: float32        ## Kosinus-Schwelle fuer Kanten/Cluster
    windowSec*: int64          ## Zeitfenster fuer Verwandtschaft
    edgesPerNode*: int         ## Top-k gezeichneter Kanten je Knoten
    minPts*: int               ## Mindestgroesse eines Clusters
    cohesion*: float32         ## Cluster-Zusammenhalt: Merge-Grenze = Schwelle * cohesion
    wordShare*: float32        ## Anteil der Wort-TF-IDF an der Aehnlichkeit (Rest: Zeichen-4-Gramme)

const
  FruitMinSize* = 4   ## ab dieser Clustergroesse wird ein Fruchtkoerper gezeichnet
  MaxEdgeBonus = 4    ## zusaetzliche Kanten je Knoten durch Duengung
  LargeGraphNodes = 1500  ## ab hier hoechstens 2 Kanten je Knoten
  CrossClusterMinSim = 0.5'f32  ## Kanten zwischen verschiedenen Clustern erst ab dieser Aehnlichkeit
  MinTitleTerms = 2  ## Artikel mit weniger Titel-Begriffen nehmen nicht an Verwandtschaft teil
  MinSeriesRepeats = 3  ## ein Titelpraefix, das so oft in einer Quelle vorkommt, ist ein Serienkopf
  MaxPrefixLen = 40     ## laengere Titelanfaenge sind kein Serienkopf
  RoundupWords = ["news", "podcast", "newsletter", "uberblick", "presseschau",
    "nachrichten", "tagesuberblick", "wochenruckblick", "ruckblick", "kurzmeldungen",
    "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag"]

func titlePrefix*(title: string): string =
  ## Anfang eines Titels bis zum ersten ": " (Rubrik/Serie, z. B. "heise-Angebot") oder
  ## " - " (dpa-Ortsmarke/Rubrik, z. B. "Berlin"); "" wenn keiner da ist.
  let colon = title.find(": ")
  if colon > 0 and colon <= MaxPrefixLen: return title[0 ..< colon]
  let dash = title.find(" - ")
  if dash > 0 and dash <= MaxPrefixLen: return title[0 ..< dash]

func dropPrefix(title, prefix: string): string =
  ## Titel ohne Praefix samt Trenner.
  let rest = title[prefix.len .. ^1]
  if rest.startsWith(": "): rest[2 .. ^1]
  elif rest.startsWith(" - "): rest[3 .. ^1]
  else: title

func isRoundup*(title: string): bool =
  ## Sammelbeitrag ("Freitag: ...", "News: ...", "Podcast 15 Minuten: ..."): er zaehlt
  ## mehrere Themen auf und verbindet sie zu Unrecht. Erkannt am Rubrik-Praefix, dessen
  ## erstes Wort ein Wochentag oder eine Sammelrubrik ist.
  let pre = titlePrefix(title)
  if pre.len == 0: return false
  let first = fold(pre.toLower).split({' ', '-'})[0]
  first in RoundupWords

func defaultParams*(): GraphParams =
  GraphParams(threshold: 0.25, windowSec: 72 * 3600, edgesPerNode: 4, minPts: 3,
    wordShare: 0.5)

func isFruit*(c: Cluster): bool = c.members.len >= FruitMinSize

type
  TokenCtx = object
    ## Nur gelesene Eingaben plus je Artikel i eigene Ausgabeplaetze tokens[i]/grams[i].
    recs: ptr UncheckedArray[ArticleRec]
    titleCount, prefixCount: ptr Table[(int, string), int]
    tokens, grams: ptr UncheckedArray[seq[string]]

proc tokenChunk(p: pointer, lo, hi: int) {.nimcall, gcsafe.} =
  let c = cast[ptr TokenCtx](p)
  for i in lo ..< hi:
    let r = c.recs[i]
    var title = r.title
    let pre = titlePrefix(title)
    if pre.len > 0 and c.prefixCount[][(r.feedId, unicode.toLower(pre))] >= MinSeriesRepeats:
      title = dropPrefix(title, pre)
    # Ein Titel ohne Thema ("tagesschau 20:00 Uhr") hat nur eine Uebersichts-Beschreibung,
    # die mehrere Themen auf einmal nennt und sie zu Unrecht verbindet (Bruecken-Artikel).
    # Ebenso Sammelbeitraege ("Freitag: ...", "News: ...").
    if c.titleCount[][(r.feedId, unicode.toLower(r.title).strip)] < 2 and
        not isRoundup(r.title) and tokenize(title).len >= MinTitleTerms:
      let text = title & " " & title & " " & r.summary
      c.tokens[i] = tokenize(text)
      c.grams[i] = charGrams(text)

proc buildGraph*(articles: seq[ArticleRec], p: GraphParams,
    attention: Table[int64, float32] = initTable[int64, float32]()): Graph =
  ## Baut den Graphen; Knoten sind nach Veroeffentlichung (dann ID) sortiert.
  ## `attention` (Artikel-ID -> Duenger) verdichtet das Netz um beachtete Themen:
  ## deren Knoten behalten mehr Kanten.
  var recs = articles
  recs.sort(proc(x, y: ArticleRec): int =
    result = cmp(x.published, y.published)
    if result == 0: result = cmp(x.id, y.id))

  # Wiederkehrende identische Titel einer Quelle (Sendungen wie "tagesthemen") sind keine
  # Geschichten: sie nehmen nicht an Verwandtschaft teil.
  var titleCount = initTable[(int, string), int]()
  for r in recs: titleCount.mgetOrPut((r.feedId, unicode.toLower(r.title).strip), 0) += 1
  # Serienkoepfe ("heise-Angebot: iX-Workshop: ...") kommen in einer Quelle immer wieder vor
  # und wuerden die Folgen der Serie untereinander verbinden: der Kopf zaehlt nicht mit.
  var prefixCount = initTable[(int, string), int]()
  for r in recs:
    let pre = titlePrefix(r.title)
    if pre.len > 0: prefixCount.mgetOrPut((r.feedId, unicode.toLower(pre)), 0) += 1
  var tokens = newSeq[seq[string]](recs.len)
  var grams = newSeq[seq[string]](recs.len)
  if recs.len > 0:
    var tctx = TokenCtx(
      recs: cast[ptr UncheckedArray[ArticleRec]](addr recs[0]),
      titleCount: addr titleCount, prefixCount: addr prefixCount,
      tokens: cast[ptr UncheckedArray[seq[string]]](addr tokens[0]),
      grams: cast[ptr UncheckedArray[seq[string]]](addr grams[0]))
    parallelFor(recs.len, 64, tokenChunk, addr tctx)
  let idf = buildIdf(tokens)
  let gramIdf = buildIdf(grams)
  var vecs = newSeq[SparseVec](recs.len)
  var times = newSeq[int64](recs.len)
  for i, r in recs:
    vecs[i] = blend(vectorize(tokens[i], idf), vectorize(grams[i], gramIdf), p.wordShare)
    times[i] = r.published
    result.nodes.add Node(id: r.id, feedId: r.feedId, title: r.title, link: r.link, summary: r.summary,
      published: r.published, cluster: -1, attention: attention.getOrDefault(r.id),
      sprout: 1.0'f32)

  let links = similarLinks(vecs, times, p.threshold, p.windowSec)
  let labels = averageLinkage(recs.len, links, p.threshold * p.cohesion, p.minPts)
  var count = 0
  for l in labels: count = max(count, l + 1)
  var raw = newSeq[Cluster](count)
  for i, l in labels:
    if l < 0: continue
    raw[l].members.add i.int32
  # Cluster nach Schluessel ordnen, damit Indizes zwischen Snapshots stabil bleiben
  for c in raw.mitems:
    c.key = high(int64)
    for m in c.members:
      c.key = min(c.key, result.nodes[m].id)
      if result.nodes[m].published >= c.latest:
        c.latest = result.nodes[m].published
        c.newest = m
  raw.sort(proc(x, y: Cluster): int = cmp(x.key, y.key))
  result.clusters = raw
  for ci, c in result.clusters.mpairs:
    for m in c.members:
      result.nodes[m].cluster = ci.int32
      c.attention += result.nodes[m].attention

  # Duengung: beachtete Cluster behalten mehr Kanten je Knoten (hoechstens +4)
  var ks = newSeq[int](recs.len)
  # grosse Graphen: weniger Kanten je Knoten (Zeichenkosten wachsen mit der Kantenzahl)
  let baseK = if recs.len > LargeGraphNodes: min(p.edgesPerNode, 2) else: p.edgesPerNode
  for i, n in result.nodes:
    ks[i] = baseK
    if n.cluster >= 0:
      ks[i] += min(int(result.clusters[n.cluster].attention), MaxEdgeBonus)
  # Nur sinnvolle Kanten zeichnen: innerhalb eines Clusters, zwischen zwei Einzelartikeln
  # oder bei sehr hoher Aehnlichkeit; schwache Bruecken zwischen Clustern entfallen.
  var kept: seq[Link]
  for l in links:
    let ca = result.nodes[l.a].cluster
    let cb = result.nodes[l.b].cluster
    if (ca >= 0 and ca == cb) or (ca < 0 and cb < 0) or l.sim >= CrossClusterMinSim:
      kept.add l
  for l in pruneTopK(kept, recs.len, ks):
    let na = result.nodes[l.a]
    let nb = result.nodes[l.b]
    result.edges.add Edge(a: l.a, b: l.b, weight: l.sim,
      kind: classifyEdge(na.feedId, nb.feedId, na.title, nb.title, na.summary,
        nb.summary, l.sim))

func hash01*(id: int64): float32 =
  ## Deterministischer Pseudozufall in [0, 1) aus einer ID.
  var x = cast[uint64](id) * 0x9E3779B97F4A7C15'u64
  x = x xor (x shr 29)
  x = x * 0xBF58476D1CE4E5B9'u64
  x = x xor (x shr 32)
  float32(x and 0xFFFFFF'u64) / float32(0x1000000)

func clusterHue*(c: Cluster): float32 =
  ## Stabile Farbe (Farbton 0..1) eines Clusters aus seinem Schluessel.
  hash01(c.key)

func fruitRadius*(c: Cluster): float32 =
  ## Welt-Radius des Fruchtkoerpers (waechst mit Clustergroesse und Aufmerksamkeit).
  16.0'f32 + 5.0'f32 * sqrt(c.members.len.float32) + 2.0'f32 * min(c.attention, 8.0'f32)

func shownPos*(n: Node): (float32, float32) =
  ## Angezeigte Position: sprossende Knoten gleiten (mit leichtem Ueberschwingen)
  ## vom Ursprung an ihren Platz.
  if n.sprout >= 1.0'f32: return (n.x, n.y)
  let t = easeOutBack(n.sprout)
  (lerp(n.originX, n.x, t), lerp(n.originY, n.y, t))

proc toRecs*(g: Graph, keep: proc(n: Node): bool): seq[ArticleRec] =
  ## Artikeldatensaetze der Knoten, die `keep` erfuellen (z. B. Suchtreffer),
  ## als Eingabe fuer einen neuen Teilgraphen.
  for n in g.nodes:
    if keep(n):
      result.add ArticleRec(id: n.id, feedId: n.feedId, title: n.title,
        summary: n.summary, link: n.link, published: n.published)
