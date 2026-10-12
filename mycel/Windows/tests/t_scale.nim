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

  test "Invertierter Index liefert dieselben Links wie der Paarvergleich":
    var vecs: seq[SparseVec]
    var times: seq[int64]
    for a in arts:
      let text = a.title & " " & a.summary
      vecs.add blend(vectorize(tokenize(text), buildIdf([tokenize(text)])),
        vectorize(charGrams(text), buildIdf([charGrams(text)])), 0.5'f32)
      times.add a.published
    let fast = similarLinks(vecs, times, 0.25'f32, 72 * 3600)
    var slow: seq[Link]
    for i in 0 ..< vecs.len:
      for j in i + 1 ..< vecs.len:
        if abs(times[i] - times[j]) > 72 * 3600: continue
        let (x, y) = if times[i] < times[j] or (times[i] == times[j]): (i, j) else: (j, i)
        let st = similarityStats(vecs[x], vecs[y])
        if isMeaningfulLink(st, 0.25'f32): slow.add (a: min(x, y).int32, b: max(x, y).int32, sim: st.sim)
    slow.sort(proc(p, q: Link): int =
      result = cmp(p.a, q.a)
      if result == 0: result = cmp(p.b, q.b))
    check fast.len > 0
    check fast == slow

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
