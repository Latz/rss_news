import std/[algorithm, monotimes, tables, times]
import unittest2
import ../[cluster, graph, layout, par, scene, similarity, synth]

suite "Skalierung (2000 Artikel)":
  let arts = syntheticArticles(2000)

  test "Generator ist deterministisch":
    check syntheticArticles(50)[10].title == syntheticArticles(50)[10].title
    check arts.len == 2000

  test "Graph und Layout in vertretbarer Zeit":
    let t0 = getMonoTime()
    var graph = buildGraph(arts, defaultParams())
    let t1 = getMonoTime()
    layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 220)
    let finished = getMonoTime()
    echo "  build ", (t1 - t0).inMilliseconds, " ms, layout ", (finished - t1).inMilliseconds, " ms, ",
      graph.nodes.len, " Knoten, ", graph.edges.len, " Kanten, ", graph.clusters.len, " Cluster"
    check graph.nodes.len == 2000
    check graph.clusters.len >= 10
    check (t1 - t0).inMilliseconds < 8000
    check (finished - t1).inMilliseconds < 8000
    for n in graph.nodes:
      check n.x == n.x and n.y == n.y  # keine NaNs

  test "Invertierter Index liefert dieselben Links wie der Paarvergleich":
    var vecs: seq[SparseVec]
    var times: seq[int64]
    for article in arts:
      let text = article.title & " " & article.summary
      vecs.add blend(vectorize(tokenize(text), buildIdf([tokenize(text)])),
        vectorize(charGrams(text), buildIdf([charGrams(text)])), 0.5'f32)
      times.add article.published
    let fast = similarLinks(vecs, times, 0.25'f32, 72 * 3600)
    var slow: seq[Link]
    for i in 0 ..< vecs.len:
      for j in i + 1 ..< vecs.len:
        if abs(times[i] - times[j]) > 72 * 3600: continue
        let (x, y) = if times[i] < times[j] or (times[i] == times[j]): (i, j) else: (j, i)
        let stats = similarityStats(vecs[x], vecs[y])
        if isMeaningfulLink(stats, 0.25'f32): slow.add (a: min(x, y).int32, b: max(x, y).int32, sim: stats.sim)
    slow.sort(proc(left, right: Link): int =
      result = cmp(left.a, right.a)
      if result == 0: result = cmp(left.b, right.b))
    check fast.len > 0
    check fast == slow

  test "Layout ist unabhaengig von der Thread-Zahl":
    let baseGraph = buildGraph(arts, defaultParams())
    var graph = baseGraph
    var otherGraph = baseGraph
    setWorkerLimit(1)
    let t0 = getMonoTime()
    layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 220)
    let t1 = getMonoTime()
    setWorkerLimit(0)
    layoutGraph(otherGraph, initTable[int64, tuple[x, y: float32]](), 220)
    let finished = getMonoTime()
    echo "  layout 1 Thread ", (t1 - t0).inMilliseconds, " ms, ", workerCount(), " Threads ",
      (finished - t1).inMilliseconds, " ms"
    for i in 0 ..< graph.nodes.len:
      check graph.nodes[i].x == otherGraph.nodes[i].x and graph.nodes[i].y == otherGraph.nodes[i].y

  test "Cluster-Ranking fuer Auto-Zoom":
    var graph = buildGraph(arts, defaultParams())
    layoutGraph(graph, initTable[int64, tuple[x, y: float32]](), 60)
    for cluster in graph.clusters.mitems: cluster.activity = 0.5
    let ranked = rankedClusters(graph)
    check ranked.len > 0
    for i in 1 ..< ranked.len:
      check graph.clusters[ranked[i - 1]].members.len >= graph.clusters[ranked[i]].members.len
    let cam = fitCluster(graph, ranked[0], 1200, 700)
    check cam.zoom >= 0.9'f32
