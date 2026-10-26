import std/[math, tables]
import unittest2
import ../[graph, layout]

proc sample(): Graph =
  var arts: seq[ArticleRec]
  for i in 0 ..< 12:
    let topic = if i < 6: "Bundestag Haushalt Debatte Koalition" else: "Sturm Orkan Norddeutschland Flut"
    arts.add ArticleRec(id: 100 + i, feedId: 1, title: topic & " Meldung " & $i,
      summary: topic, published: 1_000_000 + i * 600)
  buildGraph(arts, defaultParams())

suite "Graph und Layout":
  test "Graph bildet zwei Cluster":
    let graph = sample()
    check graph.nodes.len == 12
    check graph.clusters.len == 2
    check graph.clusters[0].isFruit and graph.clusters[1].isFruit
    check graph.nodes[0].cluster != graph.nodes[11].cluster

  test "Layout ist deterministisch":
    var first = sample()
    var second = sample()
    layoutGraph(first, initTable[int64, tuple[x, y: float32]](), 80)
    layoutGraph(second, initTable[int64, tuple[x, y: float32]](), 80)
    for i in 0 ..< first.nodes.len:
      check first.nodes[i].x == second.nodes[i].x
      check first.nodes[i].y == second.nodes[i].y

  test "Positionen bleiben stabil und sind endlich":
    var graph = sample()
    layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 120)
    for n in graph.nodes:
      check n.x.classify in {fcNormal, fcZero}
      check n.y.classify in {fcNormal, fcZero}
    let prev = graph.positions()
    var otherGraph = sample()
    seedPositions(otherGraph, prev)
    for i in 0 ..< graph.nodes.len:
      check otherGraph.nodes[i].x == graph.nodes[i].x

  test "Knoten desselben Clusters liegen naeher beieinander als Fremde":
    var graph = sample()
    layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 200)
    proc dist(first, second: Node): float32 = sqrt((first.x - second.x) ^ 2 + (first.y - second.y) ^ 2)
    var inner, outer = 0.0'f32
    for i in 0 ..< 6:
      for j in i + 1 ..< 6: inner += dist(graph.nodes[i], graph.nodes[j])
      for j in 6 ..< 12: outer += dist(graph.nodes[i], graph.nodes[j])
    check inner / 15 < outer / 36
