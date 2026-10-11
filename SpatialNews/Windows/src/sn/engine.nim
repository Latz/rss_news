## Clustering pipeline: articles -> stories (clusters) -> topic islands, plus
## importance scoring, kind classification and hero selection.
import std/[tables, algorithm, math, strutils, hashes, sets]
import types, textsim

const
  StoryCentroid = 0.24'f32
  StoryMember = 0.31'f32
  MergeThreshold = 0.30'f32
  PostingCap = 24            ## ignore terms shared by more clusters than this when finding candidates
  StoryWindow = 36 * 3600
  IslandThreshold = 0.07'f32
  SingleThreshold = 0.09'f32
  IslandCap = 40

proc fnvId*(title, domain: string): string =
  var h = 14695981039346656037'u64
  for c in title.toLowerAscii & "|" & domain:
    if c.isAlphaNumeric or c == '|':
      h = (h xor c.ord.uint64) * 1099511628211'u64
  toHex(h, 16).toLowerAscii

proc classify(a: Article, now: int64): ArticleKind =
  let t = a.title.toLowerAscii
  if "sponsored" in t or "advertorial" in t or "partner content" in t or "anzeige" in t:
    return akSponsored
  if "breaking" in t or "eilmeldung" in t or "just in" in t or "live:" in t or "live blog" in t or
     "liveblog" in t or "ticker" in t:
    return akBreaking
  if "roundup" in t or "week in" in t or "newsletter" in t or "digest" in t or "wochenrückblick" in t or
     "podcast" in t:
    return akRoundup
  if "analysis" in t or "opinion" in t or "explainer" in t or "kommentar" in t or
     t.startsWith("why ") or t.startsWith("how ") or "analyse" in t:
    return akAnalysis
  akStandard

proc recluster*(s: var CanvasState, now: int64) =
  ## Full rebuild of clusters and islands from s.articles.
  buildVectors(s.articles, s.liked)

  # --- stories: greedy centroid assignment, oldest first so ids stay stable
  var keyed: seq[(int64, string)]
  for id, a in s.articles:
    if id notin s.dismissed: keyed.add (a.publishedAt, id)
  keyed.sort()
  var ids: seq[string]
  for k in keyed: ids.add k[1]

  var cents: Table[string, Centroid]
  var clusters = initTable[string, Cluster]()
  var order: seq[string]                     # cluster creation order == index
  var members: seq[seq[ptr Article]]         # per cluster index
  var cenList: seq[Centroid]
  var inv = initTable[uint32, seq[int32]]()  # term -> clusters containing it
  var stamp: seq[int32]
  for id in ids:
    var a = addr s.articles[id]
    var best = -1
    var bestScore = 0'f32
    # candidate clusters share at least one term with the article
    var cand: seq[int32]
    for (t, _) in a.vec:
      if t in inv and inv[t].len <= PostingCap:
        for ci in inv[t]:
          if stamp[ci] != 1:
            stamp[ci] = 1
            cand.add ci
    for ci in cand:
      stamp[ci] = 0
      let cl = addr clusters[order[ci]]
      if abs(a.publishedAt - cl.newestAt) > StoryWindow: continue
      let cs = cenList[ci].sim(a.vec)
      var ms = 0'f32
      for m in members[ci]:
        ms = max(ms, dot(a.vec, m.vec))
      # centroid agreement or one strongly matching member
      let score = max(cs / StoryCentroid, ms / StoryMember)
      if score >= 1 and score > bestScore:
        bestScore = score
        best = ci.int
    if best < 0:
      best = order.len
      order.add id
      members.add @[]
      cenList.add Centroid()
      stamp.add 0
      clusters[id] = Cluster(id: id, category: a.category)
    cenList[best].add a.vec
    members[best].add a
    let cid = order[best]
    clusters[cid].articles.add id
    clusters[cid].newestAt = max(clusters[cid].newestAt, a.publishedAt)
    a.clusterId = cid
    for (t, _) in a.vec:
      var l = addr inv.mgetOrPut(t, @[])
      if l[].len == 0 or l[][^1] != best.int32: l[].add best.int32
  # merge pass: fold together stories the greedy pass split (e.g. differently-worded headlines)
  var alive = newSeq[bool](order.len)
  for i in 0 ..< alive.len: alive[i] = true
  for i in 0 ..< order.len:
    if not alive[i]: continue
    var cand: seq[int32]
    for t in cenList[i].w.keys:
      if t in inv and inv[t].len <= PostingCap:
        for cj in inv[t]:
          if cj.int > i and alive[cj] and stamp[cj] != 1:
            stamp[cj] = 1
            cand.add cj
    for cj in cand:
      stamp[cj] = 0
      let j = cj.int
      if not alive[j]: continue
      if abs(clusters[order[i]].newestAt - clusters[order[j]].newestAt) > StoryWindow: continue
      if simCC(cenList[i], cenList[j]) >= MergeThreshold:
        alive[j] = false
        for m in members[j]:
          cenList[i].add m.vec
          members[i].add m
          clusters[order[i]].articles.add m.id
          m.clusterId = order[i]
        clusters[order[i]].newestAt = max(clusters[order[i]].newestAt, clusters[order[j]].newestAt)
  var order2: seq[string]
  for i, cid in order:
    if alive[i]:
      order2.add cid
      cents[cid] = cenList[i]
    else:
      clusters.del cid
  order = order2

  # --- per-cluster stats, importance, kinds, hero
  for cid, cl in clusters.mpairs:
    var pubs = initHashSet[string]()
    for id in cl.articles: pubs.incl s.articles[id].publisher.name
    cl.publishers = @[]
    for p in pubs: cl.publishers.add p
    cl.publishers.sort()
    let np = pubs.len.float32
    let n = cl.articles.len.float32
    var catCount = initCountTable[string]()
    var bestScore = -1'f32
    for id in cl.articles:
      var a = addr s.articles[id]
      catCount.inc a.category
      let ageH = max(0, now - a.publishedAt).float32 / 3600
      a.kind = classify(a[], now)
      var sc = 1.0'f32 + 4.5'f32 * min(1'f32, ln(np) / ln(6'f32)) +
               2.0'f32 * exp(-ageH / 10) + min(1'f32, ln(1 + n) / ln(10'f32)) +
               (1 - a.feedRank) * 1.0'f32 + a.likeBoost
      if a.kind == akBreaking: sc += 1.5
      if a.kind == akSponsored: sc -= 3
      if ageH * 60 < 30 and np >= 3: sc += 0.8
      a.importanceScore = clamp(sc, 1'f32, 10'f32)
      if a.importanceScore > bestScore or
         (a.importanceScore == bestScore and a.publishedAt > s.articles[cl.leadId].publishedAt):
        bestScore = a.importanceScore
        cl.leadId = id
    cl.importanceScore = bestScore
    cl.title = s.articles[cl.leadId].title
    cl.category = catCount.largest.key
    for id in cl.articles:
      var a = addr s.articles[id]
      a.isHero = cl.articles.len >= 2 and id == cl.leadId
      if a.isHero:
        a.width = HeroW; a.height = HeroH
      else:
        a.width = CardW; a.height = CardH
      if a.summary.len == 0: a.summary = extractSummary(a[])

  # --- islands: story-level grouping by centroid similarity + category buckets
  type IB = object
    label, cat: string
    clusters: seq[string]
    cen: Centroid
    bucket: bool
  var ibs: seq[IB]
  var sortedC = order
  sortedC.sort(proc(x, y: string): int =
    let a = clusters[x]
    let b = clusters[y]
    let m = cmp(b.articles.len >= 2, a.articles.len >= 2)
    if m != 0: m else: cmp(b.importanceScore, a.importanceScore))
  for cid in sortedC:
    let cl = clusters[cid]
    let multi = cl.articles.len >= 2
    let thr = if multi: IslandThreshold else: SingleThreshold
    var bi = -1
    var bs = thr
    for i in 0 .. ibs.high:
      let ib = addr ibs[i]
      if ib.clusters.len >= IslandCap: continue
      if ib.bucket and multi: continue
      var sm = ib.cen.simCC(cents[cid])
      if ib.cat == cl.category: sm += 0.05
      if sm > bs:
        bs = sm
        bi = i
    if bi < 0 and not multi:
      for i in 0 .. ibs.high:
        if ibs[i].bucket and ibs[i].cat == cl.category and ibs[i].clusters.len < 60:
          bi = i
          break
      if bi < 0:
        ibs.add IB(cat: cl.category, bucket: true, label: cl.category)
        bi = ibs.high
    elif bi < 0:
      ibs.add IB(cat: cl.category)
      bi = ibs.high
    ibs[bi].clusters.add cid
    ibs[bi].cen.addCentroid cents[cid]

  s.islands.setLen 0
  for ib in ibs.mitems:
    var isl = Island(clusters: ib.clusters)
    if ib.bucket:
      isl.label = ib.label
    else:
      let tt = ib.cen.topTerms(2)
      isl.label = if tt.len == 0: ib.cat else: tt.join(" \xC2\xB7 ")
    isl.colorIdx = abs(hash(isl.label)) mod 10
    for cid in ib.clusters:
      let cl = clusters[cid]
      isl.articleCount += cl.articles.len
      isl.importance += cl.importanceScore * (1 + ln(cl.articles.len.float32))
      isl.newestAt = max(isl.newestAt, cl.newestAt)
    s.islands.add isl
  s.islands.sort(proc(a, b: Island): int = cmp(b.importance, a.importance))
  var seen = initCountTable[string]()
  for isl in s.islands.mitems:
    seen.inc isl.label
    if seen[isl.label] > 1: isl.label &= " " & $seen[isl.label]
  for i, isl in s.islands:
    for cid in isl.clusters: clusters[cid].islandIdx = i
  s.clusters = clusters
