import std/sets
import unittest2
import entitymesh/[hints, model]

proc node(id: int64, name: string, kind: EntityType, mentions: int32, strength = 1'f32): NodeInfo =
  NodeInfo(id: id, name: name, kind: kind, mentions: mentions, strength: strength)

proc adjacency(n: int, pairs: openArray[(int, int)]): (seq[int32], seq[int32]) =
  var edges: seq[EdgeInfo]
  for (a, b) in pairs: edges.add EdgeInfo(a: int32(a), b: int32(b), w: 1)
  let adj = buildAdjacency(n, edges)
  (adj.start, adj.other)

suite "novel links":
  test "only new links between big entities, no bylines, strongest pair first":
    let nodes = @[node(1, "A", etOrg, 9, 9), node(2, "B", etOrg, 8, 8), node(3, "C", etOrg, 7, 7),
                  node(4, "Jane", etAuthor, 6, 6), node(5, "D", etOrg, 1, 1)]
    let edges = @[EdgeInfo(a: 0, b: 1, first: 100),              # old
                  EdgeInfo(a: 0, b: 2, first: 500),              # new: strength min 7
                  EdgeInfo(a: 1, b: 2, first: 600),              # new: strength min 7, later index
                  EdgeInfo(a: 3, b: 0, first: 500, kind: rkWrote),
                  EdgeInfo(a: 0, b: 4, first: 500)]              # D is not among the top 4
    check novelLinks(nodes, edges, since = 400, top = 4) == @[1'i32, 2]
    check novelLinks(nodes, edges, since = 550, top = 4) == @[2'i32]

suite "merge hints":
  test "spelling variants, a lone surname, a genitive":
    let nodes = @[node(1, "Vladimir Putin", etPerson, 50), node(2, "Wladimir Putin", etPerson, 20),
                  node(3, "Trump", etOrg, 30), node(4, "Donald Trump", etPerson, 90),
                  node(5, "Russia", etLoc, 80), node(6, "Ukraine", etLoc, 70), node(7, "Selenskyj", etPerson, 10),
                  node(8, "Volodymyr Zelenskyy", etPerson, 40), node(9, "Merkel", etPerson, 12),
                  node(10, "Merkels", etPerson, 3)]
    let (adjacencyStart, adjacencyOther) = adjacency(nodes.len, [(0, 4), (1, 4), (2, 4), (2, 5), (3, 4), (3, 5), (6, 5), (6, 4), (7, 5),
                                         (7, 4), (8, 5), (9, 5)])
    let h = mergeHints(nodes, adjacencyStart, adjacencyOther, initHashSet[int64]())
    var got: seq[(string, string, string)]
    for hint in h: got.add (hint.dropName, hint.keepName, hint.reason)
    check ("Trump", "Donald Trump", "surname") in got
    check ("Wladimir Putin", "Vladimir Putin", "spelling") in got
    check ("Selenskyj", "Volodymyr Zelenskyy", "surname") in got
    check ("Merkels", "Merkel", "genitive") in got
    check got.len == 4
    check h[0].dropName == "Trump"                               # the most mentioned duplicate first

  test "no hint without shared neighbours, for an ambiguous surname, or when dismissed":
    let nodes = @[node(1, "Trump", etOrg, 30), node(2, "Donald Trump", etPerson, 90),
                  node(3, "Eric Trump", etPerson, 40), node(4, "X", etOrg, 5), node(5, "Y", etOrg, 5),
                  node(6, "Vladimir Putin", etPerson, 50), node(7, "Wladimir Putin", etPerson, 20)]
    # Trump shares two neighbours with both Trumps: no clear winner; the Putins share none
    let (adjacencyStart, adjacencyOther) = adjacency(nodes.len, [(0, 3), (0, 4), (1, 3), (1, 4), (2, 3), (2, 4), (5, 3), (6, 4)])
    check mergeHints(nodes, adjacencyStart, adjacencyOther, initHashSet[int64]()).len == 0
    let (st2, ot2) = adjacency(nodes.len, [(0, 3), (0, 4), (1, 3), (1, 4), (5, 3), (6, 3)])
    check mergeHints(nodes, st2, ot2, initHashSet[int64]()).len == 2
    check mergeHints(nodes, st2, ot2, toHashSet([pairKey(1, 2), pairKey(7, 6)])).len == 0

  test "a lone word is no surname of a two-word name that does not start with a first name":
    let nodes = @[node(1, "League", etOrg, 30), node(2, "Champions League", etPerson, 90),
                  node(3, "X", etOrg, 5), node(4, "Y", etOrg, 5)]
    let (adjacencyStart, adjacencyOther) = adjacency(nodes.len, [(0, 2), (0, 3), (1, 2), (1, 3)])
    check mergeHints(nodes, adjacencyStart, adjacencyOther, initHashSet[int64]()).len == 0

  test "spelling key":
    check normKey("Wladimir Putin") == normKey("Vladimir Putin")
    check normKey("Selenskyj") == normKey("Zelenskyy")
    check normKey("Jean-Luc") == normKey("Jeanluc")
    check normKey("Philipp") == normKey("Filip")
    check normKey("Merz") != normKey("Mars")
