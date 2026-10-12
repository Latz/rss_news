import std/[monotimes, tables, times, unittest]
import ../[graph, layout, par, scene, synth]

suite "Skalierung (2000 Artikel)":
  let arts = syntheticArticles(2000)

  test "Generator ist deterministisch":
    check syntheticArticles(50)[10].title == syntheticArticles(50)[10].title
    check arts.len == 2000

  test "Graph und Layout in vertretbarer Zeit":
    let t0 = getMonoTime()
    var g = buildGraph(arts, defaultParams())
    let t1 = getMonoTime()
    layoutGraph(g, initTable[int64, tuple[x, y: float32]](), 220)
    let t2 = getMonoTime()
    echo "  build ", (t1 - t0).inMilliseconds, " ms, layout ", (t2 - t1).inMilliseconds, " ms, ",
      g.nodes.len, " Knoten, ", g.edges.len, " Kanten, ", g.clusters.len, " Cluster"
    check g.nodes.len == 2000
    check g.clusters.len >= 10
    check (t1 - t0).inMilliseconds < 8000
    check (t2 - t1).inMilliseconds < 8000
    for n in g.nodes:
      check n.x == n.x and n.y == n.y  # keine NaNs

  test "Layout ist unabhaengig von der Thread-Zahl":
    let g0 = buildGraph(arts, defaultParams())
    var a = g0
    var b = g0
    setWorkerLimit(1)
    let t0 = getMonoTime()
    layoutGraph(a, initTable[int64, tuple[x, y: float32]](), 220)
    let t1 = getMonoTime()
    setWorkerLimit(0)
    layoutGraph(b, initTable[int64, tuple[x, y: float32]](), 220)
    let t2 = getMonoTime()
    echo "  layout 1 Thread ", (t1 - t0).inMilliseconds, " ms, ", workerCount(), " Threads ",
      (t2 - t1).inMilliseconds, " ms"
    for i in 0 ..< a.nodes.len:
      check a.nodes[i].x == b.nodes[i].x and a.nodes[i].y == b.nodes[i].y

  test "Cluster-Ranking fuer Auto-Zoom":
    var g = buildGraph(arts, defaultParams())
    layoutGraph(g, initTable[int64, tuple[x, y: float32]](), 60)
    for c in g.clusters.mitems: c.activity = 0.5
    let ranked = rankedClusters(g)
    check ranked.len > 0
    for i in 1 ..< ranked.len:
      check g.clusters[ranked[i - 1]].members.len >= g.clusters[ranked[i]].members.len
    let cam = fitCluster(g, ranked[0], 1200, 700)
    check cam.zoom >= 0.9'f32
