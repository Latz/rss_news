import std/[times, strutils]
import unittest2
import midashigawa/model
import midashigawa/tickerlayout

suite "tickerlayout.toUtf16Z":
  test "empty string is just the terminator":
    check toUtf16Z("") == @[0'u16]

  test "ASCII, BMP and non-BMP text become NUL-terminated UTF-16":
    check toUtf16Z("Ab") == @[65'u16, 98, 0]
    check toUtf16Z("ü€😀") == @[0x00FC'u16, 0x20AC, 0xD83D, 0xDE00, 0]

suite "tickerlayout.sameLayout":
  proc seg(key: string, startX, endX: int): Segment =
    Segment(key: key, startX: startX, prefixEndX: startX, endX: endX, displayTitle: key)

  let base = @[seg("a", 0, 90), seg("b", 100, 190)]

  test "identical layouts match":
    check sameLayout(base, @[seg("a", 0, 90), seg("b", 100, 190)])

  test "a different width, key or count does not":
    check not sameLayout(base, @[seg("a", 0, 95), seg("b", 105, 195)])
    check not sameLayout(base, @[seg("a", 0, 90), seg("c", 100, 190)])
    check not sameLayout(base, @[seg("a", 0, 90)])

  test "a new-flag difference is ignored (draw-time color only, not geometry)":
    var flagged = @[seg("a", 0, 90), seg("b", 100, 190)]
    flagged[1].headline.isNew = true
    check sameLayout(base, flagged)

suite "tickerlayout.anchoredScrollX":
  proc seg(key: string, startX, endX: int): Segment =
    Segment(key: key, startX: startX, endX: endX)

  # 10 px separator gaps; total includes the last one
  let oldSegs = @[seg("a", 0, 90), seg("b", 100, 190), seg("c", 200, 290)]
  let newSegs = @[seg("x", 0, 50), seg("a", 60, 150), seg("b", 160, 250), seg("c", 260, 350)]

  test "keeps the headline at the left edge, including the offset into it":
    check anchoredScrollX(oldSegs, 300, -150.0, newSegs, 360) == -210.0 # 50 px into b
    check anchoredScrollX(oldSegs, 300, 0.0, newSegs, 360) == -60.0     # start of a

  test "an edge inside a separator gap anchors to the next headline":
    check anchoredScrollX(oldSegs, 300, -95.0, newSegs, 360) == -155.0  # 5 px before b
    check anchoredScrollX(oldSegs, 300, -295.0, newSegs, 360) == -55.0  # wraps to a

  test "a removed anchor hands over to the next headline that still exists":
    # b (the anchor) is gone; c comes next and now starts at 100
    check anchoredScrollX(oldSegs, 300, -150.0, @[seg("a", 0, 90), seg("c", 100, 190)], 200) == -100.0

  test "a removed last headline wraps around to the first survivor":
    # the edge is 30 px into c; c is gone, so a -- now at 60 -- takes the edge
    check anchoredScrollX(oldSegs, 300, -230.0, @[seg("x", 0, 50), seg("a", 60, 150)], 160) == -60.0

  test "falls back to the strip start only when no old headline survives":
    check anchoredScrollX(oldSegs, 300, -150.0, @[seg("x", 0, 90)], 100) == 0.0

  test "the result is normalized into the new strip's range":
    let old2 = @[seg("a", 0, 40), seg("b", 50, 190)]
    check anchoredScrollX(old2, 200, -180.0, @[seg("b", 0, 90)], 100) == -30.0

  test "empty layouts fall back to 0":
    check anchoredScrollX(@[], 0, -10.0, newSegs, 360) == 0.0
    check anchoredScrollX(oldSegs, 300, -10.0, @[], 0) == 0.0
