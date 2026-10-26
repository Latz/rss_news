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

func isFruit*(cluster: Cluster): bool = cluster.members.len >= FruitMinSize

type
  TokenCtx = object
    ## Nur gelesene Eingaben plus je Artikel i eigene Ausgabeplaetze tokens[i]/grams[i].
    recs: ptr UncheckedArray[ArticleRec]
    titleCount, prefixCount: ptr Table[(int, string), int]
    tokens, grams: ptr UncheckedArray[seq[string]]

proc tokenChunk(context: pointer, lo, hi: int) {.nimcall, gcsafe.} =
  let cluster = cast[ptr TokenCtx](context)
  for i in lo ..< hi:
    let article = cluster.recs[i]
    var title = article.title
    let pre = titlePrefix(title)
    if pre.len > 0 and cluster.prefixCount[][(article.feedId, unicode.toLower(pre))] >= MinSeriesRepeats:
      title = dropPrefix(title, pre)
    # Ein Titel ohne Thema ("tagesschau 20:00 Uhr") hat nur eine Uebersichts-Beschreibung,
    # die mehrere Themen auf einmal nennt und sie zu Unrecht verbindet (Bruecken-Artikel).
    # Ebenso Sammelbeitraege ("Freitag: ...", "News: ...").
    if cluster.titleCount[][(article.feedId, unicode.toLower(article.title).strip)] < 2 and
        not isRoundup(article.title) and tokenize(title).len >= MinTitleTerms:
      let text = title & " " & title & " " & article.summary
      cluster.tokens[i] = tokenize(text)
      cluster.grams[i] = charGrams(text)

proc buildGraph*(articles: seq[ArticleRec], params: GraphParams,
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
  for article in recs: titleCount.mgetOrPut((article.feedId, unicode.toLower(article.title).strip), 0) += 1
  # Serienkoepfe ("heise-Angebot: iX-Workshop: ...") kommen in einer Quelle immer wieder vor
  # und wuerden die Folgen der Serie untereinander verbinden: der Kopf zaehlt nicht mit.
  var prefixCount = initTable[(int, string), int]()
  for article in recs:
    let pre = titlePrefix(article.title)
    if pre.len > 0: prefixCount.mgetOrPut((article.feedId, unicode.toLower(pre)), 0) += 1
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
  for i, article in recs:
    vecs[i] = blend(vectorize(tokens[i], idf), vectorize(grams[i], gramIdf), params.wordShare)
    times[i] = article.published
    result.nodes.add Node(id: article.id, feedId: article.feedId, title: article.title, link: article.link, summary: article.summary,
      published: article.published, cluster: -1, attention: attention.getOrDefault(article.id),
      sprout: 1.0'f32)

  let links = similarLinks(vecs, times, params.threshold, params.windowSec)
  let labels = averageLinkage(recs.len, links, params.threshold * params.cohesion, params.minPts)
  var count = 0
  for label in labels: count = max(count, label + 1)
  var raw = newSeq[Cluster](count)
  for i, label in labels:
    if label < 0: continue
    raw[label].members.add i.int32
  # Cluster nach Schluessel ordnen, damit Indizes zwischen Snapshots stabil bleiben
  for cluster in raw.mitems:
    cluster.key = high(int64)
    for member in cluster.members:
      cluster.key = min(cluster.key, result.nodes[member].id)
      if result.nodes[member].published >= cluster.latest:
        cluster.latest = result.nodes[member].published
        cluster.newest = member
  raw.sort(proc(x, y: Cluster): int = cmp(x.key, y.key))
  result.clusters = raw
  for clusterIndex, cluster in result.clusters.mpairs:
    for member in cluster.members:
      result.nodes[member].cluster = clusterIndex.int32
      cluster.attention += result.nodes[member].attention

  # Duengung: beachtete Cluster behalten mehr Kanten je Knoten (hoechstens +4)
  var sizes = newSeq[int](recs.len)
  # grosse Graphen: weniger Kanten je Knoten (Zeichenkosten wachsen mit der Kantenzahl)
  let baseK = if recs.len > LargeGraphNodes: min(params.edgesPerNode, 2) else: params.edgesPerNode
  for i, n in result.nodes:
    sizes[i] = baseK
    if n.cluster >= 0:
      sizes[i] += min(int(result.clusters[n.cluster].attention), MaxEdgeBonus)
  # Nur sinnvolle Kanten zeichnen: innerhalb eines Clusters, zwischen zwei Einzelartikeln
  # oder bei sehr hoher Aehnlichkeit; schwache Bruecken zwischen Clustern entfallen.
  var kept: seq[Link]
  for label in links:
    let clusterA = result.nodes[label.a].cluster
    let clusterB = result.nodes[label.b].cluster
    if (clusterA >= 0 and clusterA == clusterB) or (clusterA < 0 and clusterB < 0) or label.sim >= CrossClusterMinSim:
      kept.add label
  for label in pruneTopK(kept, recs.len, sizes):
    let nodeA = result.nodes[label.a]
    let nodeB = result.nodes[label.b]
    result.edges.add Edge(a: label.a, b: label.b, weight: label.sim,
      kind: classifyEdge(nodeA.feedId, nodeB.feedId, nodeA.title, nodeB.title, nodeA.summary,
        nodeB.summary, label.sim))

func hash01*(id: int64): float32 =
  ## Deterministischer Pseudozufall in [0, 1) aus einer ID.
  var x = cast[uint64](id) * 0x9E3779B97F4A7C15'u64
  x = x xor (x shr 29)
  x = x * 0xBF58476D1CE4E5B9'u64
  x = x xor (x shr 32)
  float32(x and 0xFFFFFF'u64) / float32(0x1000000)

func clusterHue*(cluster: Cluster): float32 =
  ## Stabile Farbe (Farbton 0..1) eines Clusters aus seinem Schluessel.
  hash01(cluster.key)

func fruitRadius*(cluster: Cluster): float32 =
  ## Welt-Radius des Fruchtkoerpers (waechst mit Clustergroesse und Aufmerksamkeit).
  16.0'f32 + 5.0'f32 * sqrt(cluster.members.len.float32) + 2.0'f32 * min(cluster.attention, 8.0'f32)

func shownPos*(n: Node): (float32, float32) =
  ## Angezeigte Position: sprossende Knoten gleiten (mit leichtem Ueberschwingen)
  ## vom Ursprung an ihren Platz.
  if n.sprout >= 1.0'f32: return (n.x, n.y)
  let sprout = easeOutBack(n.sprout)
  (lerp(n.originX, n.x, sprout), lerp(n.originY, n.y, sprout))

proc toRecs*(graph: Graph, keep: proc(n: Node): bool): seq[ArticleRec] =
  ## Artikeldatensaetze der Knoten, die `keep` erfuellen (z. B. Suchtreffer),
  ## als Eingabe fuer einen neuen Teilgraphen.
  for n in graph.nodes:
    if keep(n):
      result.add ArticleRec(id: n.id, feedId: n.feedId, title: n.title,
        summary: n.summary, link: n.link, published: n.published)
