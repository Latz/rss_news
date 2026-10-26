import unittest2
import entitymesh/[pathfinding, model]

type G = object
  n: int
  edges: seq[EdgeInfo]
  adj: tuple[start, edge, other: seq[int32]]

proc mk(n: int, edges: seq[(int, int, float32)]): G =
  result.n = n
  for (a, b, w) in edges: result.edges.add EdgeInfo(a: int32(a), b: int32(b), w: w, kind: rkCo)
  result.adj = buildAdjacency(n, result.edges)

proc run(graph: G, source, target: int, allowed: seq[bool] = @[], decay = 1'f32, maxHops = MaxHops): PathResult =
  var finder: PathFinder
  finder.find(graph.n, graph.adj.start, graph.adj.edge, graph.adj.other, graph.edges, decay, source, target, allowed, maxHops)

suite "pathfinding":
  test "a chain A-X-Y-B":
    let path = mk(4, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32)]).run(0, 3)
    check path.nodes == @[0'i32, 1, 2, 3]
    check path.edges == @[0'i32, 1, 2]

  test "the path runs from source to target whatever the stored edge direction":
    let path = mk(3, @[(2, 1, 3'f32), (1, 0, 3'f32)]).run(0, 2)
    check path.nodes == @[0'i32, 1, 2]

  test "fewer hops beat a stronger detour; equal hops go to the stronger relations":
    let direct = mk(4, @[(0, 3, 0.5'f32), (0, 1, 6'f32), (1, 2, 6'f32), (2, 3, 6'f32)])
    check direct.run(0, 3).nodes == @[0'i32, 3]
    let two = mk(4, @[(0, 1, 0.5'f32), (1, 3, 0.5'f32), (0, 2, 6'f32), (2, 3, 6'f32)])
    check two.run(0, 3).nodes == @[0'i32, 2, 3]

  test "no connection, same node, out of range":
    let graph = mk(4, @[(0, 1, 3'f32), (2, 3, 3'f32)])
    check graph.run(0, 3).nodes.len == 0
    check graph.run(1, 1).nodes.len == 0
    check graph.run(0, 9).nodes.len == 0

  test "decayed edges are dead":
    let graph = mk(3, @[(0, 1, 1'f32), (1, 2, 1'f32)])
    check graph.run(0, 2).nodes.len == 3
    check graph.run(0, 2, decay = 0.05'f32).nodes.len == 0

  test "hidden nodes are not crossed, but source and target need not be shown":
    let graph = mk(4, @[(0, 1, 3'f32), (1, 3, 3'f32), (0, 2, 1'f32), (2, 3, 1'f32)])
    check graph.run(0, 3, @[false, false, true, false]).nodes == @[0'i32, 2, 3]
    check graph.run(0, 3, @[false, false, false, false]).nodes.len == 0

  test "a hub is avoided when a detour of the same length exists":
    var edges: seq[(int, int, float32)] = @[(0, 1, 3'f32), (1, 2, 3'f32), (0, 3, 3'f32), (3, 2, 3'f32)]
    for i in 4 ..< 260: edges.add (1, i, 1'f32)               # node 1 gets far more than 200 edges
    check mk(260, edges).run(0, 2).nodes == @[0'i32, 3, 2]

  test "maxHops":
    let graph = mk(5, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32), (3, 4, 3'f32)])
    check graph.run(0, 4, maxHops = 3).nodes.len == 0
    check graph.run(0, 4, maxHops = 4).nodes.len == 5

  test "one finder serves many searches":
    let graph = mk(4, @[(0, 1, 3'f32), (1, 2, 3'f32), (2, 3, 3'f32)])
    var finder: PathFinder
    for k in 0 ..< 5:
      let path = finder.find(graph.n, graph.adj.start, graph.adj.edge, graph.adj.other, graph.edges, 1, 3, 0)
      check path.nodes == @[3'i32, 2, 1, 0]
