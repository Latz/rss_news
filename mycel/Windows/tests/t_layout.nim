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
    let g = sample()
    check g.nodes.len == 12
    check g.clusters.len == 2
    check g.clusters[0].isFruit and g.clusters[1].isFruit
    check g.nodes[0].cluster != g.nodes[11].cluster

  test "Layout ist deterministisch":
    var a = sample()
    var b = sample()
    layoutGraph(a, initTable[int64, tuple[x, y: float32]](), 80)
    layoutGraph(b, initTable[int64, tuple[x, y: float32]](), 80)
    for i in 0 ..< a.nodes.len:
      check a.nodes[i].x == b.nodes[i].x
      check a.nodes[i].y == b.nodes[i].y

  test "Positionen bleiben stabil und sind endlich":
    var g = sample()
    layoutGraph(g, initTable[int64, tuple[x, y: float32]](), 120)
    for n in g.nodes:
      check n.x.classify in {fcNormal, fcZero}
      check n.y.classify in {fcNormal, fcZero}
    let prev = g.positions()
    var g2 = sample()
    seedPositions(g2, prev)
    for i in 0 ..< g.nodes.len:
      check g2.nodes[i].x == g.nodes[i].x

  test "Knoten desselben Clusters liegen naeher beieinander als Fremde":
    var g = sample()
    layoutGraph(g, initTable[int64, tuple[x, y: float32]](), 200)
    proc dist(a, b: Node): float32 = sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2)
    var inner, outer = 0.0'f32
    for i in 0 ..< 6:
      for j in i + 1 ..< 6: inner += dist(g.nodes[i], g.nodes[j])
      for j in 6 ..< 12: outer += dist(g.nodes[i], g.nodes[j])
    check inner / 15 < outer / 36
