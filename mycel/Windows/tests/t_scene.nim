import std/[tables]
import unittest2
import ../[graph, layout, scene]

proc sample(): Graph =
  var arts: seq[ArticleRec]
  for i in 0 ..< 12:
    let topic = if i < 6: "Bundestag Haushalt Debatte Koalition" else: "Sturm Orkan Norddeutschland Flut"
    arts.add ArticleRec(id: 100 + i, feedId: 1, title: topic & " Meldung " & $i,
      summary: topic, published: 1_000_000 + i * 600)
  result = buildGraph(arts, defaultParams())
  layoutGraph(result, initTable[int64, tuple[x, y: float32]](), 120)

suite "Fruchtkoerper-Klick":
  test "Mittelpunkt trifft den Fruchtkoerper, Ferne nicht":
    var graph = sample()
    let cam = Camera(zoom: 1.7'f32, offsetX: 300, offsetY: 200)
    check graph.clusters.len == 2
    for clusterIndex, cluster in graph.clusters:
      check cluster.isFruit
      let (sx, sy) = cam.worldToScreen(cluster.cx, cluster.cy)
      check fruitAt(graph, cam, sx, sy) == clusterIndex
      check fruitAt(graph, cam, sx + 5000, sy) == -1

  test "Kompostierte Cluster sind nicht klickbar":
    var graph = sample()
    let cam = Camera(zoom: 1, offsetX: 0, offsetY: 0)
    graph.clusters[0].rot = 0.9'f32
    check fruitAt(graph, cam, graph.clusters[0].cx, graph.clusters[0].cy) == -1

  test "fitCluster zentriert den Cluster und zoomt mindestens auf die Vorgabe":
    let graph = sample()
    for clusterIndex in 0 ..< graph.clusters.len:
      let cam = fitCluster(graph, clusterIndex, 1200, 700, 1.5'f32)
      check cam.zoom >= 1.5'f32
      var minX, minY = high(float32)
      var maxX, maxY = low(float32)
      for member in graph.clusters[clusterIndex].members:
        minX = min(minX, graph.nodes[member].x)
        maxX = max(maxX, graph.nodes[member].x)
        minY = min(minY, graph.nodes[member].y)
        maxY = max(maxY, graph.nodes[member].y)
      let (sx, sy) = cam.worldToScreen((minX + maxX) / 2, (minY + maxY) / 2)
      check abs(sx - 600) < 0.5 and abs(sy - 350) < 0.5
