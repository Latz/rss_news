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
  for character in title.toLowerAscii & "|" & domain:
    if character.isAlphaNumeric or character == '|':
      h = (h xor character.ord.uint64) * 1099511628211'u64
  toHex(h, 16).toLowerAscii

proc classify(article: Article, now: int64): ArticleKind =
  discard now
  let t = article.title.toLowerAscii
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

proc recluster*(state: var CanvasState, now: int64) =
  ## Full rebuild of clusters and islands from s.articles.
  buildVectors(state.articles, state.liked)

  # --- stories: greedy centroid assignment, oldest first so ids stay stable
  var keyed: seq[(int64, string)]
  for id, article in state.articles:
    if id notin state.dismissed: keyed.add (article.publishedAt, id)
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
    var article = addr state.articles[id]
    var best = -1
    var bestScore = 0'f32
    # candidate clusters share at least one term with the article
    var cand: seq[int32]
    for (term, _) in article.vec:
      if term in inv and inv[term].len <= PostingCap:
        for clusterIndex in inv[term]:
          if stamp[clusterIndex] != 1:
            stamp[clusterIndex] = 1
            cand.add clusterIndex
    for clusterIndex in cand:
      stamp[clusterIndex] = 0
      let clusterPtr = addr clusters[order[clusterIndex]]
      if abs(article.publishedAt - clusterPtr.newestAt) > StoryWindow: continue
      let centroidSim = cenList[clusterIndex].sim(article.vec)
      var maxSim = 0'f32
      for member in members[clusterIndex]:
        maxSim = max(maxSim, dot(article.vec, member.vec))
      # centroid agreement or one strongly matching member
      let score = max(centroidSim / StoryCentroid, maxSim / StoryMember)
      if score >= 1 and score > bestScore:
        bestScore = score
        best = clusterIndex.int
    if best < 0:
      best = order.len
      order.add id
      members.add @[]
      cenList.add Centroid()
      stamp.add 0
      clusters[id] = Cluster(id: id, category: article.category)
    cenList[best].add article.vec
    members[best].add article
    let cid = order[best]
    clusters[cid].articles.add id
    clusters[cid].newestAt = max(clusters[cid].newestAt, article.publishedAt)
    article.clusterId = cid
    for (term, _) in article.vec:
      var postings = addr inv.mgetOrPut(term, @[])
      if postings[].len == 0 or postings[][^1] != best.int32: postings[].add best.int32
  # merge pass: fold together stories the greedy pass split (e.g. differently-worded headlines)
  var alive = newSeq[bool](order.len)
  for i in 0 ..< alive.len: alive[i] = true
  for i in 0 ..< order.len:
    if not alive[i]: continue
    var cand: seq[int32]
    for term in cenList[i].w.keys:
      if term in inv and inv[term].len <= PostingCap:
        for otherIndex in inv[term]:
          if otherIndex.int > i and alive[otherIndex] and stamp[otherIndex] != 1:
            stamp[otherIndex] = 1
            cand.add otherIndex
    for otherIndex in cand:
      stamp[otherIndex] = 0
      let j = otherIndex.int
      if not alive[j]: continue
      if abs(clusters[order[i]].newestAt - clusters[order[j]].newestAt) > StoryWindow: continue
      if simCC(cenList[i], cenList[j]) >= MergeThreshold:
        alive[j] = false
        for member in members[j]:
          cenList[i].add member.vec
          members[i].add member
          clusters[order[i]].articles.add member.id
          member.clusterId = order[i]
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
  for cid, clusterPtr in clusters.mpairs:
    var pubs = initHashSet[string]()
    for id in clusterPtr.articles: pubs.incl state.articles[id].publisher.name
    clusterPtr.publishers = @[]
    for publisher in pubs: clusterPtr.publishers.add publisher
    clusterPtr.publishers.sort()
    let publisherCount = pubs.len.float32
    let n = clusterPtr.articles.len.float32
    var catCount = initCountTable[string]()
    var bestScore = -1'f32
    for id in clusterPtr.articles:
      var article = addr state.articles[id]
      catCount.inc article.category
      let ageH = max(0, now - article.publishedAt).float32 / 3600
      article.kind = classify(article[], now)
      var importance = 1.0'f32 + 4.5'f32 * min(1'f32, ln(publisherCount) / ln(6'f32)) +
               2.0'f32 * exp(-ageH / 10) + min(1'f32, ln(1 + n) / ln(10'f32)) +
               (1 - article.feedRank) * 1.0'f32 + article.likeBoost
      if article.kind == akBreaking: importance += 1.5
      if article.kind == akSponsored: importance -= 3
      if ageH * 60 < 30 and publisherCount >= 3: importance += 0.8
      article.importanceScore = clamp(importance, 1'f32, 10'f32)
      if article.importanceScore > bestScore or
         (article.importanceScore == bestScore and article.publishedAt > state.articles[clusterPtr.leadId].publishedAt):
        bestScore = article.importanceScore
        clusterPtr.leadId = id
    clusterPtr.importanceScore = bestScore
    clusterPtr.title = state.articles[clusterPtr.leadId].title
    clusterPtr.category = catCount.largest.key
    for id in clusterPtr.articles:
      var article = addr state.articles[id]
      article.isHero = clusterPtr.articles.len >= 2 and id == clusterPtr.leadId
      if article.isHero:
        article.width = HeroW; article.height = HeroH
      else:
        article.width = CardW; article.height = CardH
      if article.summary.len == 0: article.summary = extractSummary(article[])

  # --- islands: story-level grouping by centroid similarity + category buckets
  type IB = object
    label, cat: string
    clusters: seq[string]
    cen: Centroid
    bucket: bool
  var ibs: seq[IB]
  var sortedC = order
  sortedC.sort(proc(x, y: string): int =
    let article = clusters[x]
    let cluster = clusters[y]
    let member = cmp(cluster.articles.len >= 2, article.articles.len >= 2)
    if member != 0: member else: cmp(cluster.importanceScore, article.importanceScore))
  for cid in sortedC:
    let clusterPtr = clusters[cid]
    let multi = clusterPtr.articles.len >= 2
    let thr = if multi: IslandThreshold else: SingleThreshold
    var bestIndex = -1
    var bestSim = thr
    for i in 0 .. ibs.high:
      let island = addr ibs[i]
      if island.clusters.len >= IslandCap: continue
      if island.bucket and multi: continue
      var similarity = island.cen.simCC(cents[cid])
      if island.cat == clusterPtr.category: similarity += 0.05
      if similarity > bestSim:
        bestSim = similarity
        bestIndex = i
    if bestIndex < 0 and not multi:
      for i in 0 .. ibs.high:
        if ibs[i].bucket and ibs[i].cat == clusterPtr.category and ibs[i].clusters.len < 60:
          bestIndex = i
          break
      if bestIndex < 0:
        ibs.add IB(cat: clusterPtr.category, bucket: true, label: clusterPtr.category)
        bestIndex = ibs.high
    elif bestIndex < 0:
      ibs.add IB(cat: clusterPtr.category)
      bestIndex = ibs.high
    ibs[bestIndex].clusters.add cid
    ibs[bestIndex].cen.addCentroid cents[cid]

  state.islands.setLen 0
  for island in ibs.mitems:
    var isl = Island(clusters: island.clusters)
    if island.bucket:
      isl.label = island.label
    else:
      let topTerms = island.cen.topTerms(2)
      isl.label = if topTerms.len == 0: island.cat else: topTerms.join(" \xC2\xB7 ")
    isl.colorIdx = abs(hash(isl.label)) mod 10
    for cid in island.clusters:
      let clusterPtr = clusters[cid]
      isl.articleCount += clusterPtr.articles.len
      isl.importance += clusterPtr.importanceScore * (1 + ln(clusterPtr.articles.len.float32))
      isl.newestAt = max(isl.newestAt, clusterPtr.newestAt)
    state.islands.add isl
  state.islands.sort(proc(article, cluster: Island): int = cmp(cluster.importance, article.importance))
  var seen = initCountTable[string]()
  for isl in state.islands.mitems:
    seen.inc isl.label
    if seen[isl.label] > 1: isl.label &= " " & $seen[isl.label]
  for i, isl in state.islands:
    for cid in isl.clusters: clusters[cid].islandIdx = i
  state.clusters = clusters
