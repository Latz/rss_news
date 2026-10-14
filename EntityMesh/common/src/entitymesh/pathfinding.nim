## "Bridge search": the strongest short chain of relations between two entities of the snapshot (A -> X -> Y -> B).
## Dijkstra over the snapshot's CSR adjacency with an early exit when the target is settled. Every edge costs at least 1,
## so fewer hops win; between chains of equal length the one with the stronger (less decayed) relations wins. The scratch
## arrays live in the PathFinder and are reused: a search allocates nothing but its result.
import ./model

const
  MaxHops* = 8
  HubDegree = 200                ## an intermediate node with more edges than this costs one more: chains should not all run through "Germany"
  StrongWeight = 6'f32           ## the weight from which an edge counts as fully strong (same scale as graph.normWeight)

type
  PathResult* = object
    nodes*: seq[int32]           ## node indices from the source to the target (empty = no path)
    edges*: seq[int32]           ## edge indices, edges[k] joins nodes[k] and nodes[k+1]
    cost*: float32

  PathFinder* = object
    dist: seq[float32]
    prev, prevEdge: seq[int32]
    stamp: seq[uint32]           ## dist/prev of node i are valid when stamp[i] == epoch: no clearing between searches
    epoch: uint32
    heap: seq[(float32, int32)]

proc heapPush(h: var seq[(float32, int32)], item: (float32, int32)) =
  h.add item
  var i = h.len - 1
  while i > 0:
    let p = (i - 1) shr 1
    if h[p][0] <= h[i][0]: break
    swap(h[p], h[i])
    i = p

proc heapPop(h: var seq[(float32, int32)]): (float32, int32) =
  result = h[0]
  let last = system.pop(h)
  if h.len == 0: return
  h[0] = last
  var i = 0
  while true:
    let l = 2 * i + 1
    if l >= h.len: break
    var m = l
    if l + 1 < h.len and h[l + 1][0] < h[l][0]: m = l + 1
    if h[i][0] <= h[m][0]: break
    swap(h[i], h[m])
    i = m

proc edgeCost*(w: float32): float32 =
  ## Cost of an edge of effective weight w: 1 (strong) .. 3 (faint).
  1'f32 + 2'f32 * (1'f32 - min(1'f32, w / StrongWeight))

proc find*(pf: var PathFinder, n: int, adjStart, adjEdge, adjOther: seq[int32], edges: seq[EdgeInfo], decay: float32,
           src, dst: int, allowed: openArray[bool] = [], maxHops = MaxHops): PathResult =
  ## `decay` scales the snapshot's edge weights to now (model.decay); edges below PruneTheta are dead. Intermediate nodes
  ## must be `allowed` (empty = all), source and target need not be.
  if src < 0 or dst < 0 or src >= n or dst >= n or src == dst or adjStart.len != n + 1: return
  if pf.dist.len < n:
    pf.dist.setLen(n); pf.prev.setLen(n); pf.prevEdge.setLen(n); pf.stamp.setLen(n)
  inc pf.epoch
  if pf.epoch == 0:                                       # wrapped around: forget everything once
    for s in pf.stamp.mitems: s = 0
    pf.epoch = 1
  pf.heap.setLen(0)
  pf.dist[src] = 0; pf.stamp[src] = pf.epoch; pf.prev[src] = -1
  pf.heap.heapPush (0'f32, int32(src))
  var found = false
  while pf.heap.len > 0:
    let (d, u32) = pf.heap.heapPop()
    let u = int(u32)
    if d > pf.dist[u]: continue                           # an outdated queue entry
    if u == dst:
      found = true
      break
    for q in adjStart[u] ..< adjStart[u + 1]:
      let v = int(adjOther[q])
      if v != dst and allowed.len == n and not allowed[v]: continue
      let ei = adjEdge[q]
      let w = edges[ei].w * decay
      if w < PruneTheta: continue
      var c = d + edgeCost(w)
      if v != dst and adjStart[v + 1] - adjStart[v] > HubDegree: c += 1
      if pf.stamp[v] != pf.epoch or c < pf.dist[v]:
        pf.stamp[v] = pf.epoch
        pf.dist[v] = c
        pf.prev[v] = int32(u)
        pf.prevEdge[v] = ei
        pf.heap.heapPush (c, int32(v))
  if not found: return
  var v = dst
  while v != src:
    result.nodes.add int32(v)
    result.edges.add pf.prevEdge[v]
    v = int(pf.prev[v])
  result.nodes.add int32(src)
  if result.edges.len > maxHops:
    result = PathResult()
    return
  # reverse in place: source first
  var i = 0
  var j = result.nodes.high
  while i < j:
    swap(result.nodes[i], result.nodes[j])
    inc i; dec j
  i = 0; j = result.edges.high
  while i < j:
    swap(result.edges[i], result.edges[j])
    inc i; dec j
  result.cost = pf.dist[dst]
