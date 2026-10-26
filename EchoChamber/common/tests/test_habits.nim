import std/[sequtils]
import unittest2
import ../src/[habits, model]

proc d(id, dom: string, x, y: float32, read = false): Dot =
  Dot(id: id, title: "t " & id, url: "https://" & dom & "/" & id, domain: dom, x: x, y: y, read: read, publishedAt: 1)
proc r(id, dom: string, x: float32): ReadRec = ReadRec(id: id, domain: dom, x: x, y: 0.5, readAt: 5)

suite "habits":
  test "too few reads: no score, but stats exist":
    let all = @[d("a", "x.de", -0.5, 0.5), d("b", "y.de", 0.5, 0.5)]
    let h = computeHabits(@[r("a", "x.de", -0.5)], all, @[], 14)
    check h.score == -1 and h.readCount == 1
    check abs(h.meanReadX + 0.5) < 1e-6 and abs(h.meanAllX) < 1e-6
  test "one-sided single-publisher reading scores narrow, varied reading scores open":
    var all: seq[Dot]
    for i in 0 ..< 20: all.add d("n" & $i, "pub" & $(i mod 5) & ".de", float32(i mod 5) * 0.4 - 0.8, 0.6)
    var narrow, open: seq[ReadRec]
    for i in 0 ..< 6: narrow.add r("n" & $(i * 5), "pub0.de", -0.8)       # all from pub0, all sceptical
    for i in 0 ..< 10: open.add r("n" & $i, "pub" & $(i mod 5) & ".de", float32(i mod 5) * 0.4 - 0.8)
    let narrowHabits = computeHabits(narrow, all, @[], 14)
    let openHabits = computeHabits(open, all, @[], 14)
    check narrowHabits.score > 55
    check openHabits.score < 35
    check narrowHabits.score > openHabits.score
    check narrowHabits.diversity < openHabits.diversity
  test "stories compared and suggestions from the other side":
    let all = @[d("a", "x.de", -0.7, 0.6, true), d("b", "y.de", 0.6, 0.6), d("c", "z.de", -0.6, 0.6, true),
                d("e", "w.de", 0.5, 0.9), d("f", "v.de", -0.3, 0.9)]
    let clusters = @[ClusterInfo(id: "c1", name: "Haushalt · Streit", memberIds: @["a", "b", "c"], publishers: 3)]
    let h = computeHabits(@[r("a", "x.de", -0.7), r("c", "z.de", -0.6)], all, clusters, 14)
    check h.storiesRead == 1 and h.storiesCompared == 0
    check h.suggestions.len >= 1
    check h.suggestions[0].id == "b"
    check h.suggestions.allIt(it.id notin ["a", "c"])
    check h.suggestions.allIt(it.x > 0)
  test "empty input":
    let h = computeHabits(@[], @[], @[], 14)
    check h.readCount == 0 and h.score == -1 and h.suggestions.len == 0
