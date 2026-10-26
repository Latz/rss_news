import std/[tables]
import unittest2
import ../[aging, anim, graph, layout]

const Day = 86400'i64

proc article(id: int64, topic: string, published: int64): ArticleRec =
  ArticleRec(id: id, feedId: 1, title: topic & " Meldung " & $id, summary: topic,
    published: published)

proc topicGraph(newest: int64, attention = initTable[int64, float32]()): Graph =
  var arts: seq[ArticleRec]
  for i in 0 ..< 5:
    arts.add article(100 + i, "Bundestag Haushalt Debatte Koalition", newest - i * 600)
  buildGraph(arts, defaultParams(), attention)

suite "Verrottung":
  test "Frist: bis rotDays lebendig, danach linear bis Kompost":
    check rotLevel(6 * Day, 0, 7) == 0
    check rotLevel(7 * Day, 0, 7) == 0
    check rotLevel(14 * Day, 0, 7) == 0.5'f32
    check rotLevel(21 * Day, 0, 7) == 1.0'f32
    check rotLevel(400 * Day, 0, 7) == 1.0'f32
    check rotLevel(-5 * Day, 0, 7) == 0  # Zukunft ist nie verrottet

  test "Zustandsuebergaenge bei simulierter Zeit":
    var seen: seq[AgeState]
    for day in [0, 6, 8, 11, 15, 18, 25]:
      let state = ageState(rotLevel(day * Day, 0, 7))
      if seen.len == 0 or seen[^1] != state: seen.add state
    check seen == @[asAlive, asFading, asRotting, asComposted]

  test "Duenger verlaengert die Frist (gedeckelt)":
    check rotLevel(10 * Day, 3, 7) == 0
    check rotLevel(10 * Day, 0, 7) > 0
    check rotLevel(40 * Day, 100, 7) == rotLevel(40 * Day, 10, 7)
    check attentionScore(2, 120) == 4

  test "Cluster altert gemeinsam, Aktivitaet sinkt":
    let t0 = 5_000_000'i64
    var graph = topicGraph(t0)
    graph.applyAging(t0 + Day, 7)
    check graph.clusters.len == 1
    check graph.clusters[0].rot == 0
    check graph.clusters[0].activity < 1.0'f32 and graph.clusters[0].activity > 0
    graph.applyAging(t0 + 16 * Day, 7)
    check graph.clusters[0].rot > 0.4'f32
    for n in graph.nodes: check n.rot == graph.clusters[0].rot and n.rotShown == n.rot
    graph.applyAging(t0 + 3 * Day, 7)
    check graph.clusters[0].activity == 0

  test "Aufmerksamkeit haelt das Thema am Leben und verdichtet das Netz":
    let t0 = 5_000_000'i64
    var plain = topicGraph(t0)
    var att = initTable[int64, float32]()
    att[100] = 6.0'f32
    var fed = topicGraph(t0, att)
    plain.applyAging(t0 + 12 * Day, 7)
    fed.applyAging(t0 + 12 * Day, 7)
    check plain.clusters[0].rot > 0
    check fed.clusters[0].rot == 0
    check fed.clusters[0].attention == 6.0'f32
    check fed.edges.len >= plain.edges.len
    check fed.clusters[0].fruitRadius > plain.clusters[0].fruitRadius

suite "Animation":
  test "Easing-Endpunkte":
    check easeOutCubic(0) == 0
    check easeOutCubic(1) == 1
    check easeOutBack(0) == 0
    check abs(easeOutBack(1) - 1) < 1e-5
    check easeOutBack(0.8) > 1.0'f32  # Ueberschwingen
    check easeOutCubic(2) == 1  # geklemmt

  test "Annaeherung ist framerate-unabhaengig":
    var total = 0.0'f32
    for _ in 0 ..< 60: total = approach(total, 1, 2, 1.0'f32 / 60)
    let approached = approach(0, 1, 2, 1)
    check abs(total - approached) < 1e-4

  test "Puls bleibt in der Amplitude":
    for i in 0 ..< 100:
      let pulsed = pulse(i.float32 * 0.1'f32, 0.5, 0.07)
      check pulsed >= 0.93'f32 - 1e-4 and pulsed <= 1.07'f32 + 1e-4

suite "Spross":
  test "Neue Knoten sprossen aus ihrem staerksten bekannten Nachbarn":
    let t0 = 5_000_000'i64
    var old = topicGraph(t0)
    layoutGraph(old, initTable[int64, tuple[x, y: float32]](), 60)
    let known = old.positions()
    var arts: seq[ArticleRec]
    for i in 0 ..< 5: arts.add article(100 + i, "Bundestag Haushalt Debatte Koalition", t0 - i * 600)
    arts.add article(999, "Bundestag Haushalt Debatte Koalition", t0 + 3600)
    var graph = buildGraph(arts, defaultParams())
    layoutGraph(graph, known, 20, 3.0'f32)
    graph.markSprouts(known)
    var sprouting = 0
    for n in graph.nodes:
      if n.id == 999:
        inc sprouting
        check n.sprout == 0
        check n.originX != n.x or n.originY != n.y
        let (sx, sy) = n.shownPos
        check sx == n.originX and sy == n.originY
      else:
        check n.sprout == 1
    check sprouting == 1

  test "Erster Snapshot sprosst nicht":
    var graph = topicGraph(5_000_000)
    graph.markSprouts(initTable[int64, tuple[x, y: float32]]())
    for n in graph.nodes: check n.sprout == 1
