import std/[sequtils, strutils]
import unittest2
import ../[eventlog, graph]

proc node(id: int64, title: string, rot = 0.0'f32, cluster = -1'i32): Node =
  Node(id: id, title: title, rot: rot, cluster: cluster, published: id, sprout: 1.0'f32)

suite "Ereignisprotokoll":
  test "Neue Schlagzeilen, neueste zuerst und gekappt":
    var a: Graph
    a.nodes = @[node(1, "alt")]
    var b: Graph
    b.nodes = @[node(1, "alt"), node(2, "zwei"), node(3, "drei"), node(4, "vier")]
    let ev = diffSnapshots(a, b, maxNew = 2)
    check ev.len == 3
    check ev[0] == (kind: evNew, text: "Neu: vier")
    check ev[1].text == "Neu: drei"
    check "1 weitere" in ev[2].text

  test "Verrottungswechsel eines Themas und eines Einzelartikels":
    var a: Graph
    a.nodes = @[node(1, "A", 0.0, 0), node(2, "B", 0.0, 0), node(3, "Einzeln", 0.0)]
    a.clusters = @[Cluster(key: 1, members: @[0'i32, 1], newest: 1, rot: 0.0)]
    var b = a
    b.clusters[0].rot = 0.5'f32     # verrottet
    b.nodes[2].rot = 1.0'f32        # kompostiert
    let ev = diffSnapshots(a, b)
    check ev.len == 2
    check ev.allIt(it.kind == evRot)
    check "verrottet" in ev[0].text and "B (2 Artikel)" in ev[0].text
    check "kompostiert" in ev[1].text and "Einzeln" in ev[1].text

  test "Belebung wird gemeldet, unveraenderter Zustand nicht":
    var a: Graph
    a.nodes = @[node(1, "A", 0.5, 0)]
    a.clusters = @[Cluster(key: 1, members: @[0'i32], newest: 0, rot: 0.5)]
    check diffSnapshots(a, a).len == 0
    var b = a
    b.clusters[0].rot = 0.0'f32
    let ev = diffSnapshots(a, b)
    check ev.len == 1 and ev[0].kind == evInfo

  test "Protokoll kappt die aeltesten Eintraege":
    var log: EventLog
    for i in 0 ..< MaxLogEntries + 5: log.add("00:00:00", evInfo, $i)
    check log.entries.len == MaxLogEntries
    check log.entries[0].text == "5"
