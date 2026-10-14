import unittest2
import entitymesh/[clustering, model]

proc build(n: int, es: seq[(int, int, float32)]): Clusters =
  var edges: seq[EdgeInfo]
  var infos: seq[NodeInfo]
  for i in 0 ..< n: infos.add NodeInfo(id: int64(100 + i), strength: float32(n - i))
  for (a, b, w) in es: edges.add EdgeInfo(a: int32(a), b: int32(b), w: w, kind: rkCo)
  let adj = buildAdjacency(n, edges)
  detectClusters(n, edges, adj.start, adj.edge, adj.other, infos)

proc clique(lo, hi: int, w: float32): seq[(int, int, float32)] =
  for a in lo .. hi:
    for b in a + 1 .. hi: result.add (a, b, w)

suite "clustering":
  test "two cliques joined by a weak bridge are two clusters":
    let es = clique(0, 5, 3) & clique(6, 11, 3) & @[(5, 6, 0.3'f32)]
    let c = build(12, es)
    check c.key.len == 2
    for i in 1 .. 5: check c.id[i] == c.id[0]
    for i in 7 .. 11: check c.id[i] == c.id[6]
    check c.id[0] != c.id[6]
    check c.id[0] == 0                               # the cluster of the strongest node comes first
    check c.key[0] == 100
    check c.top[0] == [0'i32, 1, 2]

  test "small groups and isolated nodes belong to no cluster":
    let c = build(8, clique(0, 3, 2) & @[(4, 5, 5'f32)])
    check c.key.len == 1
    check c.id[4] == -1 and c.id[5] == -1 and c.id[6] == -1 and c.id[7] == -1

  test "edges below the prune threshold do not connect":
    let c = build(6, clique(0, 2, 1) & clique(3, 5, 1) & @[(2, 3, 0.01'f32)])
    check c.key.len == 2

  test "the result is deterministic":
    let es = clique(0, 9, 2) & clique(10, 19, 2) & @[(3, 12, 0.5'f32), (9, 10, 0.4'f32)]
    check build(20, es).id == build(20, es).id

  test "empty and tiny graphs":
    check build(0, @[]).id.len == 0
    check build(1, @[]).id == @[-1'i32]
    check build(2, @[(0, 1, 5'f32)]).key.len == 0
