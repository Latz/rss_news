import std/[os, times]
import unittest2
import ../[graph, searchwork, synth]

suite "Such-Worker":
  test "Ergebnis kommt im Thread, nur die neueste Generation zaehlt":
    var searcher: Searcher
    searcher.startSearcher()
    defer: searcher.stopSearcher()
    let arts = syntheticArticles(300)
    for gen in 1 .. 2:
      searcher.submit SearchJob(gen: gen, recs: arts, params: defaultParams(),
        now: getTime().toUnix, rotDays: 7, maxRot: 0.45'f32)
    var res: SearchDone
    var got = false
    for _ in 0 ..< 500:
      if searcher.nextDone(res):
        got = true
        if res.gen == 2: break
      else: sleep(20)
    check got
    check res.gen == 2
    check res.graph.nodes.len == 300
    for n in res.graph.nodes:
      check n.rot <= 0.45'f32
      check n.x == n.x and n.y == n.y
