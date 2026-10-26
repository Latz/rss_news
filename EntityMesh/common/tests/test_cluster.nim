import unittest2
import entitymesh/[clustering, model]

proc build(n: int, edgeList: seq[(int, int, float32)]): Clusters =
  var edges: seq[EdgeInfo]
  var infos: seq[NodeInfo]
  for i in 0 ..< n: infos.add NodeInfo(id: int64(100 + i), strength: float32(n - i))
  for (a, b, w) in edgeList: edges.add EdgeInfo(a: int32(a), b: int32(b), w: w, kind: rkCo)
  let adj = buildAdjacency(n, edges)
  detectClusters(n, edges, adj.start, adj.edge, adj.other, infos)

proc clique(lo, hi: int, w: float32): seq[(int, int, float32)] =
  for first in lo .. hi:
    for second in first + 1 .. hi: result.add (first, second, w)

suite "clustering":
  test "two cliques joined by a weak bridge are two clusters":
    let edges = clique(0, 5, 3) & clique(6, 11, 3) & @[(5, 6, 0.3'f32)]
    let clusters = build(12, edges)
    check clusters.key.len == 2
    for i in 1 .. 5: check clusters.id[i] == clusters.id[0]
    for i in 7 .. 11: check clusters.id[i] == clusters.id[6]
    check clusters.id[0] != clusters.id[6]
    check clusters.id[0] == 0                               # the cluster of the strongest node comes first
    check clusters.key[0] == 100
    check clusters.top[0] == [0'i32, 1, 2]

  test "small groups and isolated nodes belong to no cluster":
    let clusters = build(8, clique(0, 3, 2) & @[(4, 5, 5'f32)])
    check clusters.key.len == 1
    check clusters.id[4] == -1 and clusters.id[5] == -1 and clusters.id[6] == -1 and clusters.id[7] == -1

  test "edges below the prune threshold do not connect":
    let clusters = build(6, clique(0, 2, 1) & clique(3, 5, 1) & @[(2, 3, 0.01'f32)])
    check clusters.key.len == 2

  test "the result is deterministic":
    let edges = clique(0, 9, 2) & clique(10, 19, 2) & @[(3, 12, 0.5'f32), (9, 10, 0.4'f32)]
    check build(20, edges).id == build(20, edges).id

  test "empty and tiny graphs":
    check build(0, @[]).id.len == 0
    check build(1, @[]).id == @[-1'i32]
    check build(2, @[(0, 1, 5'f32)]).key.len == 0

  test "cluster links sum the edges between clusters, honour the relation filter and the shown nodes":
    let ids = @[0'i32, 0, 1, 1, 2, -1]
    let edges = @[EdgeInfo(a: 0, b: 2, w: 1, kind: rkCoop), EdgeInfo(a: 1, b: 3, w: 2, kind: rkAcq),
                  EdgeInfo(a: 0, b: 1, w: 9, kind: rkCoop),                 # inside one cluster
                  EdgeInfo(a: 2, b: 4, w: 5, kind: rkCo),                   # co-occurrence: filtered
                  EdgeInfo(a: 3, b: 5, w: 5, kind: rkCoop),                 # a node without a cluster
                  EdgeInfo(a: 3, b: 4, w: 0.5, kind: rkCoop)]
    let active = [false, true, true, true, true]
    let links = clusterLinks(edges, ids, @[], active, 0.08)
    check links.len == 2
    check links[0].a == 0 and links[0].b == 1 and links[0].w == 3
    check links[1].a == 1 and links[1].b == 2 and links[1].w == 0.5
    let hidden = clusterLinks(edges, ids, @[true, false, true, true, true, true], active, 0.08)
    check hidden.len == 2 and hidden[0].a == 0 and hidden[0].b == 1 and hidden[0].w == 1
    check clusterLinks(edges, ids, @[], active, 1).len == 1
