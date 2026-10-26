## Community detection: the entities are grouped into topic clusters by asynchronous label propagation (Raghavan et
## al.). Every node starts with a label of its own and repeatedly takes the label with the largest summed edge weight in
## its neighbourhood; densely connected groups end up sharing one label. The edge weights are the effective weights of the
## snapshot, so decayed relations count less. Runs on the worker thread when a snapshot is built (new articles, reload,
## hourly decay) and never in the UI loop. O(iterations * edges), no allocations in the sweeps.
import std/[tables, algorithm]
import ./model

const
  MaxIterations* = 10
  MinClusterSize* = 3            ## a smaller group is not a topic: its nodes get cluster -1

type
  Clusters* = object
    id*: seq[int32]              ## per node: dense cluster id (0 = the cluster holding the strongest node), -1 = none
    key*: seq[int64]             ## per cluster: entity id of its strongest member (a stable basis for the colour)
    top*: seq[array[3, int32]]   ## per cluster: the three strongest members (node indices, -1 = fewer members)
    size*: seq[int32]

proc detectClusters*(n: int, edges: seq[EdgeInfo], adjStart, adjEdge, adjOther: seq[int32], infos: seq[NodeInfo],
                     maxIter = MaxIterations, minSize = MinClusterSize): Clusters =
  ## `adj*` is the CSR adjacency of `edges` (model.buildAdjacency). Deterministic: the visiting order comes from a
  ## fixed pseudo-random sequence (a plain 0..n-1 sweep would let low indices dominate), ties go to the label of the
  ## strongest single edge, then to the smaller label.
  result.id = newSeq[int32](n)
  for i in 0 ..< n: result.id[i] = -1
  if n == 0 or adjStart.len != n + 1: return
  var label = newSeq[int32](n)
  var order = newSeq[int32](n)
  for i in 0 ..< n:
    label[i] = int32(i)
    order[i] = int32(i)
  var seed = uint64(n) * 2862933555777941757'u64 + 3037000493'u64
  for i in countdown(n - 1, 1):                           # Fisher-Yates with an LCG
    seed = seed * 6364136223846793005'u64 + 1442695040888963407'u64
    let j = int((seed shr 33) mod uint64(i + 1))
    swap(order[i], order[j])
  var sum = newSeq[float32](n)                            # per label: weight sum / strongest edge in the current neighbourhood
  var peak = newSeq[float32](n)
  var touched = newSeq[int32]()
  for iter in 0 ..< maxIter:
    var changed = 0
    for oi in 0 ..< n:
      let i = int(order[oi])
      touched.setLen(0)
      for q in adjStart[i] ..< adjStart[i + 1]:
        let w = edges[adjEdge[q]].w
        if w < PruneTheta or edges[adjEdge[q]].kind == rkWrote: continue   # a byline is no topic
        let neighbourLabel = int(label[adjOther[q]])
        if sum[neighbourLabel] == 0: touched.add int32(neighbourLabel)
        sum[neighbourLabel] += w
        if w > peak[neighbourLabel]: peak[neighbourLabel] = w
      if touched.len > 0:
        var best = int(touched[0])
        for index in 1 ..< touched.len:
          let neighbourLabel = int(touched[index])
          if sum[neighbourLabel] > sum[best] or (sum[neighbourLabel] == sum[best] and (peak[neighbourLabel] > peak[best] or (peak[neighbourLabel] == peak[best] and neighbourLabel < best))):
            best = neighbourLabel
        if best != int(label[i]):
          label[i] = int32(best)
          inc changed
        for neighbourLabel in touched:
          sum[neighbourLabel] = 0
          peak[neighbourLabel] = 0
    if changed == 0: break
  # dense ids by first appearance (the snapshot is sorted by rank, so cluster 0 holds the strongest node)
  var dense = newSeq[int32](n)
  for i in 0 ..< n: dense[i] = -1
  var count = newSeq[int32]()
  for i in 0 ..< n:
    let nodeLabel = int(label[i])
    if dense[nodeLabel] < 0:
      dense[nodeLabel] = int32(count.len)
      count.add 0
    inc count[dense[nodeLabel]]
  var keep = newSeq[int32](count.len)                     # old dense id -> final id, -1 = too small
  var k = 0'i32
  for cluster in 0 ..< count.len:
    if count[cluster] >= minSize:
      keep[cluster] = k
      inc k
      result.size.add count[cluster]
    else: keep[cluster] = -1
  result.key = newSeq[int64](k)
  result.top = newSeq[array[3, int32]](k)
  var topStrength = newSeq[array[3, float32]](k)
  for cluster in 0 ..< int(k):
    result.top[cluster] = [-1'i32, -1, -1]
    topStrength[cluster] = [-1'f32, -1, -1]
  for i in 0 ..< n:
    let cluster = keep[dense[label[i]]]
    result.id[i] = cluster
    if cluster < 0: continue
    let strength = if i < infos.len: infos[i].strength else: 0'f32
    var slot = 3
    while slot > 0 and strength > topStrength[cluster][slot - 1]: dec slot  # insertion into the sorted top three
    if slot < 3:
      for slotIndex in countdown(2, slot + 1):
        topStrength[cluster][slotIndex] = topStrength[cluster][slotIndex - 1]
        result.top[cluster][slotIndex] = result.top[cluster][slotIndex - 1]
      topStrength[cluster][slot] = strength
      result.top[cluster][slot] = int32(i)
  for cluster in 0 ..< int(k):
    let index = result.top[cluster][0]
    result.key[cluster] = if index >= 0 and int(index) < infos.len: infos[index].id else: int64(cluster)

type
  ClusterLink* = object        ## the summed weight of the edges between two different clusters
    a*, b*: int32              ## cluster ids, a < b
    w*: float32

proc clusterLinks*(edges: seq[EdgeInfo], cluster: seq[int32], shown: seq[bool], relOn: array[RelKind, bool],
                   minW: float32): seq[ClusterLink] =
  ## Edges between two shown nodes of different clusters, of a relation kind that is switched on and at least `minW`
  ## strong, summed per cluster pair; strongest first (ties: smaller ids). Used for the collapsed overview.
  var sums = initTable[int64, float32]()
  for edge in edges:
    let fromNode = int(edge.a)
    let toNode = int(edge.b)
    if fromNode >= cluster.len or toNode >= cluster.len or edge.w < minW or not relOn[edge.kind]: continue
    if (shown.len > 0 and (not shown[fromNode] or not shown[toNode])): continue
    var fromCluster = cluster[fromNode]
    var toCluster = cluster[toNode]
    if fromCluster < 0 or toCluster < 0 or fromCluster == toCluster: continue
    if fromCluster > toCluster: swap(fromCluster, toCluster)
    sums.mgetOrPut((int64(fromCluster) shl 32) or int64(toCluster), 0'f32) += edge.w
  for k, w in sums:
    result.add ClusterLink(a: int32(k shr 32), b: int32(k and 0xFFFFFFFF'i64), w: w)
  result.sort(proc (x, y: ClusterLink): int =
    let clusterIndex = cmp(y.w, x.w)
    if clusterIndex != 0: clusterIndex elif x.a != y.a: cmp(x.a, y.a) else: cmp(x.b, y.b))
