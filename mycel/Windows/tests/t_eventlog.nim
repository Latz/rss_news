import std/[sequtils, strutils]
import unittest2
import ../[eventlog, graph]

proc node(id: int64, title: string, rot = 0.0'f32, cluster = -1'i32): Node =
  Node(id: id, title: title, rot: rot, cluster: cluster, published: id, sprout: 1.0'f32)

suite "Ereignisprotokoll":
  test "Neue Schlagzeilen, neueste zuerst und gekappt":
    var before: Graph
    before.nodes = @[node(1, "alt")]
    var after: Graph
    after.nodes = @[node(1, "alt"), node(2, "zwei"), node(3, "drei"), node(4, "vier")]
    let events = diffSnapshots(before, after, maxNew = 2)
    check events.len == 3
    check events[0] == (kind: evNew, text: "Neu: vier")
    check events[1].text == "Neu: drei"
    check "1 weitere" in events[2].text

  test "Verrottungswechsel eines Themas und eines Einzelartikels":
    var before: Graph
    before.nodes = @[node(1, "A", 0.0, 0), node(2, "B", 0.0, 0), node(3, "Einzeln", 0.0)]
    before.clusters = @[Cluster(key: 1, members: @[0'i32, 1], newest: 1, rot: 0.0)]
    var after = before
    after.clusters[0].rot = 0.5'f32     # verrottet
    after.nodes[2].rot = 1.0'f32        # kompostiert
    let events = diffSnapshots(before, after)
    check events.len == 2
    check events.allIt(it.kind == evRot)
    check "verrottet" in events[0].text and "B (2 Artikel)" in events[0].text
    check "kompostiert" in events[1].text and "Einzeln" in events[1].text

  test "Belebung wird gemeldet, unveraenderter Zustand nicht":
    var before: Graph
    before.nodes = @[node(1, "A", 0.5, 0)]
    before.clusters = @[Cluster(key: 1, members: @[0'i32], newest: 0, rot: 0.5)]
    check diffSnapshots(before, before).len == 0
    var after = before
    after.clusters[0].rot = 0.0'f32
    let events = diffSnapshots(before, after)
    check events.len == 1 and events[0].kind == evInfo

  test "Protokoll kappt die aeltesten Eintraege":
    var log: EventLog
    for i in 0 ..< MaxLogEntries + 5: log.add("00:00:00", evInfo, $i)
    check log.entries.len == MaxLogEntries
    check log.entries[0].text == "5"
