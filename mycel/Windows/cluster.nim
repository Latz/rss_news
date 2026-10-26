## Clustering ueber Vektor-Naehe und Zeitfenster (Average-Linkage). Rein, deterministisch.
import std/[algorithm, heapqueue, sequtils, tables]
import par, similarity

type
  Link* = tuple[a, b: int32, sim: float32]
    ## Aehnlichkeitskante zwischen den Eintraegen `a` < `b` (Indizes).

const
  SolidSharedTerms = 3           ## ab so vielen gemeinsamen Begriffen genuegt die Schwelle
  TwoTermExtraSim = 0.10'f32      ## bei genau 2 Begriffen (z. B. "Donald Trump") ...
  DominantTermWeight = 0.45'f32   ## bei genau 1 Begriff muss dieser den Vektor dominieren ...
  SingleTermExtraSim = 0.20'f32   ## ... und die Aehnlichkeit noch deutlicher ueber der Schwelle liegen

func isMeaningfulLink*(stats: tuple[sim: float32, shared: int, strongest: float32],
    threshold: float32): bool =
  ## Ein Link braucht Kosinus >= Schwelle und genug *gemeinsame* Begriffe: ab 3 genuegt
  ## die Schwelle; bei 2 muss die Aehnlichkeit deutlich darueber liegen (zwei haeufige
  ## Namen wie "Donald Trump" verbinden sonst verschiedene Geschichten); ein einzelner
  ## gemeinsamer Begriff zaehlt nur, wenn er beide Vektoren dominiert und die
  ## Aehnlichkeit noch hoeher ist.
  if stats.sim < threshold: return false
  if stats.shared >= SolidSharedTerms: return true
  if stats.shared == 2: return stats.sim >= threshold + TwoTermExtraSim
  stats.shared == 1 and stats.strongest >= DominantTermWeight and
    stats.sim >= threshold + SingleTermExtraSim

type
  LinkCtx = object
    ## Nur gelesene Eingaben plus je Position `oi` ein eigener Ausgabepuffer.
    ## Positionen `oi` zaehlen in zeitlicher Reihenfolge (`order`). Der invertierte
    ## Index (CSR) liefert je Wort-Term die Positionen aller Artikel, die ihn enthalten.
    vecs: ptr UncheckedArray[SparseVec]
    times: ptr UncheckedArray[int64]
    order: ptr UncheckedArray[int32]
    outs: ptr UncheckedArray[seq[Link]]
    docStart, docTerms: ptr UncheckedArray[int32]   ## Wort-Terme je Position
    postStart, postItems: ptr UncheckedArray[int32] ## Positionen je Term (aufsteigend)
    n: int
    threshold: float32
    windowSec: int64

proc linkChunk(rawContext: pointer, lo, hi: int) {.nimcall, gcsafe.} =
  ## Prueft nur Paare, die mindestens ein Wort gemeinsam haben (ohne gemeinsames Wort
  ## ist `isMeaningfulLink` nie wahr) und im Zeitfenster liegen.
  let context = cast[ptr LinkCtx](rawContext)
  var seen = newSeq[int32](context.n)   # Stempel oi + 1 = Kandidat schon vorgemerkt
  var cand: seq[int32]
  for orderIndex in lo ..< hi:
    let i = context.order[orderIndex]
    let tEnd = context.times[i] + context.windowSec
    cand.setLen(0)
    for k in context.docStart[orderIndex] ..< context.docStart[orderIndex + 1]:
      let term = context.docTerms[k]
      # erster Eintrag mit Position > oi (binaere Suche)
      var link = context.postStart[term]
      var h = context.postStart[term + 1]
      while link < h:
        let middle = (link + h) div 2
        if context.postItems[middle] <= orderIndex.int32: link = middle + 1 else: h = middle
      for position in link ..< context.postStart[term + 1]:
        let otherItem = context.postItems[position]
        if context.times[context.order[otherItem]] > tEnd: break
        if seen[otherItem] != orderIndex.int32 + 1:
          seen[otherItem] = orderIndex.int32 + 1
          cand.add otherItem
    for otherItem in cand:
      let j = context.order[otherItem]
      let stats = similarityStats(context.vecs[i], context.vecs[j])
      if isMeaningfulLink(stats, context.threshold):
        context.outs[orderIndex].add (a: min(i, j), b: max(i, j), sim: stats.sim)

proc similarLinks*(vecs: seq[SparseVec], times: seq[int64],
    threshold: float32, windowSec: int64): seq[Link] =
  ## Alle sinnvollen Paare (siehe `isMeaningfulLink`), deren Zeitabstand <= `windowSec` ist.
  ## Kandidaten kommen aus einem invertierten Wort-Index statt aus allen Paaren im
  ## Zeitfenster; die Positionen werden parallel abgearbeitet, das Ergebnis ist nach
  ## (a, b) sortiert.
  if vecs.len == 0: return
  var order = newSeq[int32](vecs.len)
  for i in 0 ..< order.len: order[i] = i.int32
  order.sort(proc(x, y: int32): int =
    result = cmp(times[x], times[y])
    if result == 0: result = cmp(x, y))
  # Index aufbauen: Terme dicht durchnummerieren, dann CSR je Dokument und je Term
  var termIdx = initTable[uint32, int32]()
  var docStart = newSeq[int32](order.len + 1)
  var docTerms: seq[int32]
  for orderIndex in 0 ..< order.len:
    for vector in vecs[order[orderIndex]]:
      if (vector.id and GramFlag) == 0:
        let nextIdx = termIdx.len.int32
        docTerms.add termIdx.mgetOrPut(vector.id, nextIdx)
    docStart[orderIndex + 1] = docTerms.len.int32
  var postStart = newSeq[int32](termIdx.len + 1)
  for term in docTerms: inc postStart[term + 1]
  for term in 0 ..< termIdx.len: postStart[term + 1] += postStart[term]
  var postItems = newSeq[int32](docTerms.len)
  var fill = postStart
  for orderIndex in 0 ..< order.len:
    for k in docStart[orderIndex] ..< docStart[orderIndex + 1]:
      let term = docTerms[k]
      postItems[fill[term]] = orderIndex.int32
      inc fill[term]
  var outs = newSeq[seq[Link]](order.len)
  # Zeiger auf evtl. leere Arrays vermeiden (dann gibt es keine Kandidaten)
  if docTerms.len == 0: return
  var ctx = LinkCtx(
    vecs: cast[ptr UncheckedArray[SparseVec]](unsafeAddr vecs[0]),
    times: cast[ptr UncheckedArray[int64]](unsafeAddr times[0]),
    order: cast[ptr UncheckedArray[int32]](addr order[0]),
    outs: cast[ptr UncheckedArray[seq[Link]]](addr outs[0]),
    docStart: cast[ptr UncheckedArray[int32]](addr docStart[0]),
    docTerms: cast[ptr UncheckedArray[int32]](addr docTerms[0]),
    postStart: cast[ptr UncheckedArray[int32]](addr postStart[0]),
    postItems: cast[ptr UncheckedArray[int32]](addr postItems[0]),
    n: order.len, threshold: threshold, windowSec: windowSec)
  parallelFor(order.len, 64, linkChunk, addr ctx)
  for other in outs: result.add other
  result.sort(proc(x, y: Link): int =
    result = cmp(x.a, y.a)
    if result == 0: result = cmp(x.b, y.b))

proc pruneTopK*(links: seq[Link], n: int, sizes: openArray[int]): seq[Link] =
  ## Behaelt je Knoten hoechstens `ks[i]` seiner staerksten Kanten (eine Kante
  ## bleibt, wenn sie fuer mindestens einen Endpunkt zu dessen Top-k gehoert).
  var per = newSeq[seq[int]](n)
  for idx, link in links:
    per[link.a].add idx
    per[link.b].add idx
  var keep = newSeq[bool](links.len)
  for i, list in per.mpairs:
    list.sort(proc(x, y: int): int =
      result = cmp(links[y].sim, links[x].sim)
      if result == 0: result = cmp(x, y))
    for idx in list[0 ..< min(sizes[i], list.len)]: keep[idx] = true
  for idx, link in links:
    if keep[idx]: result.add link

proc pruneTopK*(links: seq[Link], n, k: int): seq[Link] =
  ## Wie oben mit gleichem `k` fuer alle Knoten.
  pruneTopK(links, n, newSeqWith(n, k))

proc averageLinkage*(n: int, links: seq[Link], minAvg: float32, minSize = 3): seq[int] =
  ## Hierarchisches Clustering mit Durchschnittsverbindung (UPGMA) auf dem duennen
  ## Link-Graphen. Der Abstand zweier Cluster ist der Mittelwert **aller**
  ## Paarahnlichkeiten; nicht verlinkte Paare zaehlen 0. Cluster werden in absteigender
  ## Durchschnittsaehnlichkeit verschmolzen, solange diese >= `minAvg` ist. Anders als
  ## Single-Link (DBSCAN) bilden Ketten A-B-C-D deshalb keinen Cluster: Ein neuer
  ## Artikel muss zu *vielen* Mitgliedern passen.
  ## Liefert je Eintrag die Cluster-Nummer (0.., nach kleinstem Mitglied geordnet) oder
  ## -1, wenn der Cluster kleiner als `minSize` ist.
  type Entry = tuple[negAvg: float32, a, b: int32, verA, verB: int32]
  var members = newSeq[seq[int32]](n)
  var alive = newSeq[bool](n)
  var version = newSeq[int32](n)
  var sums = newSeq[Table[int32, float32]](n)   # Summe der Paarahnlichkeiten zu anderen Clustern
  for i in 0 ..< n:
    members[i] = @[i.int32]
    alive[i] = true
  var heap = initHeapQueue[Entry]()
  for link in links:
    sums[link.a][link.b] = link.sim
    sums[link.b][link.a] = link.sim
    heap.push (negAvg: -link.sim, a: link.a, b: link.b, verA: 0'i32, verB: 0'i32)

  proc avg(first, second: int32, sum: float32): float32 =
    sum / (members[first].len * members[second].len).float32

  while heap.len > 0:
    let top = heap.pop()
    let first = top.a
    let second = top.b
    if not (alive[first] and alive[second]) or version[first] != top.verA or version[second] != top.verB:
      continue   # veralteter Eintrag
    if -top.negAvg < minAvg: break
    # b in a verschmelzen
    for x, sumValue in sums[second]:
      if x == first: continue
      sums[first][x] = sums[first].getOrDefault(x) + sumValue
    members[first].add members[second]
    members[second].setLen(0)
    alive[second] = false
    sums[first].del second
    for x in sums[second].keys:
      if x == first: continue
      sums[x].del second
      sums[x][first] = sums[first][x]
    sums[second].clear()
    inc version[first]
    for x, sumValue in sums[first]:
      let average = avg(first, x, sumValue)
      if average >= minAvg:
        heap.push (negAvg: -average, a: min(first, x), b: max(first, x),
          verA: (if first < x: version[first] else: version[x]),
          verB: (if first < x: version[x] else: version[first]))

  result = newSeq[int](n)
  for i in 0 ..< n: result[i] = -1
  var next = 0
  var rootsByMin: seq[(int32, int32)]   # (kleinstes Mitglied, Cluster-Index)
  for i in 0 ..< n:
    if alive[i] and members[i].len >= minSize:
      rootsByMin.add (members[i].min, i.int32)
  rootsByMin.sort()
  for (_, root) in rootsByMin:
    for member in members[root]: result[member] = next
    inc next
