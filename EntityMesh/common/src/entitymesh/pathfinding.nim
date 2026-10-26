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
    let parent = (i - 1) shr 1
    if h[parent][0] <= h[i][0]: break
    swap(h[parent], h[i])
    i = parent

proc heapPop(h: var seq[(float32, int32)]): (float32, int32) =
  result = h[0]
  let last = system.pop(h)
  if h.len == 0: return
  h[0] = last
  var i = 0
  while true:
    let left = 2 * i + 1
    if left >= h.len: break
    var smallest = left
    if left + 1 < h.len and h[left + 1][0] < h[left][0]: smallest = left + 1
    if h[i][0] <= h[smallest][0]: break
    swap(h[i], h[smallest])
    i = smallest

proc edgeCost*(w: float32): float32 =
  ## Cost of an edge of effective weight w: 1 (strong) .. 3 (faint).
  1'f32 + 2'f32 * (1'f32 - min(1'f32, w / StrongWeight))

proc find*(finder: var PathFinder, n: int, adjStart, adjEdge, adjOther: seq[int32], edges: seq[EdgeInfo], decay: float32,
           src, dst: int, allowed: openArray[bool] = [], maxHops = MaxHops): PathResult =
  ## `decay` scales the snapshot's edge weights to now (model.decay); edges below PruneTheta are dead. Intermediate nodes
  ## must be `allowed` (empty = all), source and target need not be.
  if src < 0 or dst < 0 or src >= n or dst >= n or src == dst or adjStart.len != n + 1: return
  if finder.dist.len < n:
    finder.dist.setLen(n); finder.prev.setLen(n); finder.prevEdge.setLen(n); finder.stamp.setLen(n)
  inc finder.epoch
  if finder.epoch == 0:                                       # wrapped around: forget everything once
    for stamp in finder.stamp.mitems: stamp = 0
    finder.epoch = 1
  finder.heap.setLen(0)
  finder.dist[src] = 0; finder.stamp[src] = finder.epoch; finder.prev[src] = -1
  finder.heap.heapPush (0'f32, int32(src))
  var found = false
  while finder.heap.len > 0:
    let (distance, u32) = finder.heap.heapPop()
    let node = int(u32)
    if distance > finder.dist[node]: continue                           # an outdated queue entry
    if node == dst:
      found = true
      break
    for q in adjStart[node] ..< adjStart[node + 1]:
      let neighbour = int(adjOther[q])
      if neighbour != dst and allowed.len == n and not allowed[neighbour]: continue
      let ei = adjEdge[q]
      let w = edges[ei].w * decay
      if w < PruneTheta: continue
      var cost = distance + edgeCost(w)
      if neighbour != dst and adjStart[neighbour + 1] - adjStart[neighbour] > HubDegree: cost += 1
      if finder.stamp[neighbour] != finder.epoch or cost < finder.dist[neighbour]:
        finder.stamp[neighbour] = finder.epoch
        finder.dist[neighbour] = cost
        finder.prev[neighbour] = int32(node)
        finder.prevEdge[neighbour] = ei
        finder.heap.heapPush (cost, int32(neighbour))
  if not found: return
  var neighbour = dst
  while neighbour != src:
    result.nodes.add int32(neighbour)
    result.edges.add finder.prevEdge[neighbour]
    neighbour = int(finder.prev[neighbour])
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
  result.cost = finder.dist[dst]
