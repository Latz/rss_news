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

func isMeaningfulLink*(st: tuple[sim: float32, shared: int, strongest: float32],
    threshold: float32): bool =
  ## Ein Link braucht Kosinus >= Schwelle und genug *gemeinsame* Begriffe: ab 3 genuegt
  ## die Schwelle; bei 2 muss die Aehnlichkeit deutlich darueber liegen (zwei haeufige
  ## Namen wie "Donald Trump" verbinden sonst verschiedene Geschichten); ein einzelner
  ## gemeinsamer Begriff zaehlt nur, wenn er beide Vektoren dominiert und die
  ## Aehnlichkeit noch hoeher ist.
  if st.sim < threshold: return false
  if st.shared >= SolidSharedTerms: return true
  if st.shared == 2: return st.sim >= threshold + TwoTermExtraSim
  st.shared == 1 and st.strongest >= DominantTermWeight and
    st.sim >= threshold + SingleTermExtraSim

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

proc linkChunk(p: pointer, lo, hi: int) {.nimcall, gcsafe.} =
  ## Prueft nur Paare, die mindestens ein Wort gemeinsam haben (ohne gemeinsames Wort
  ## ist `isMeaningfulLink` nie wahr) und im Zeitfenster liegen.
  let c = cast[ptr LinkCtx](p)
  var seen = newSeq[int32](c.n)   # Stempel oi + 1 = Kandidat schon vorgemerkt
  var cand: seq[int32]
  for oi in lo ..< hi:
    let i = c.order[oi]
    let tEnd = c.times[i] + c.windowSec
    cand.setLen(0)
    for k in c.docStart[oi] ..< c.docStart[oi + 1]:
      let t = c.docTerms[k]
      # erster Eintrag mit Position > oi (binaere Suche)
      var l = c.postStart[t]
      var h = c.postStart[t + 1]
      while l < h:
        let m = (l + h) div 2
        if c.postItems[m] <= oi.int32: l = m + 1 else: h = m
      for q in l ..< c.postStart[t + 1]:
        let oj = c.postItems[q]
        if c.times[c.order[oj]] > tEnd: break
        if seen[oj] != oi.int32 + 1:
          seen[oj] = oi.int32 + 1
          cand.add oj
    for oj in cand:
      let j = c.order[oj]
      let st = similarityStats(c.vecs[i], c.vecs[j])
      if isMeaningfulLink(st, c.threshold):
        c.outs[oi].add (a: min(i, j), b: max(i, j), sim: st.sim)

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
  for oi in 0 ..< order.len:
    for e in vecs[order[oi]]:
      if (e.id and GramFlag) == 0:
        let nextIdx = termIdx.len.int32
        docTerms.add termIdx.mgetOrPut(e.id, nextIdx)
    docStart[oi + 1] = docTerms.len.int32
  var postStart = newSeq[int32](termIdx.len + 1)
  for t in docTerms: inc postStart[t + 1]
  for t in 0 ..< termIdx.len: postStart[t + 1] += postStart[t]
  var postItems = newSeq[int32](docTerms.len)
  var fill = postStart
  for oi in 0 ..< order.len:
    for k in docStart[oi] ..< docStart[oi + 1]:
      let t = docTerms[k]
      postItems[fill[t]] = oi.int32
      inc fill[t]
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
  for o in outs: result.add o
  result.sort(proc(x, y: Link): int =
    result = cmp(x.a, y.a)
    if result == 0: result = cmp(x.b, y.b))

proc pruneTopK*(links: seq[Link], n: int, ks: openArray[int]): seq[Link] =
  ## Behaelt je Knoten hoechstens `ks[i]` seiner staerksten Kanten (eine Kante
  ## bleibt, wenn sie fuer mindestens einen Endpunkt zu dessen Top-k gehoert).
  var per = newSeq[seq[int]](n)
  for idx, l in links:
    per[l.a].add idx
    per[l.b].add idx
  var keep = newSeq[bool](links.len)
  for i, list in per.mpairs:
    list.sort(proc(x, y: int): int =
      result = cmp(links[y].sim, links[x].sim)
      if result == 0: result = cmp(x, y))
    for idx in list[0 ..< min(ks[i], list.len)]: keep[idx] = true
  for idx, l in links:
    if keep[idx]: result.add l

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
  for l in links:
    sums[l.a][l.b] = l.sim
    sums[l.b][l.a] = l.sim
    heap.push (negAvg: -l.sim, a: l.a, b: l.b, verA: 0'i32, verB: 0'i32)

  proc avg(a, b: int32, sum: float32): float32 =
    sum / (members[a].len * members[b].len).float32

  while heap.len > 0:
    let top = heap.pop()
    let a = top.a
    let b = top.b
    if not (alive[a] and alive[b]) or version[a] != top.verA or version[b] != top.verB:
      continue   # veralteter Eintrag
    if -top.negAvg < minAvg: break
    # b in a verschmelzen
    for x, s in sums[b]:
      if x == a: continue
      sums[a][x] = sums[a].getOrDefault(x) + s
    members[a].add members[b]
    members[b].setLen(0)
    alive[b] = false
    sums[a].del b
    for x in sums[b].keys:
      if x == a: continue
      sums[x].del b
      sums[x][a] = sums[a][x]
    sums[b].clear()
    inc version[a]
    for x, s in sums[a]:
      let v = avg(a, x, s)
      if v >= minAvg:
        heap.push (negAvg: -v, a: min(a, x), b: max(a, x),
          verA: (if a < x: version[a] else: version[x]),
          verB: (if a < x: version[x] else: version[a]))

  result = newSeq[int](n)
  for i in 0 ..< n: result[i] = -1
  var next = 0
  var rootsByMin: seq[(int32, int32)]   # (kleinstes Mitglied, Cluster-Index)
  for i in 0 ..< n:
    if alive[i] and members[i].len >= minSize:
      rootsByMin.add (members[i].min, i.int32)
  rootsByMin.sort()
  for (_, root) in rootsByMin:
    for m in members[root]: result[m] = next
    inc next
