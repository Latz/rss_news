## Tests for tickerlayout.nim's wraparound hit-testing and dedup-key
## derivation. Plain `import`, not `include` -- unlike fetcher.nim's
## private helpers, everything here is genuinely exported (tickerwindow.nim
## needs it from a separate module too), and the module is Qt-free by
## design, so no Qt toolchain is needed to compile or run this.

import std/[times]
import unittest2
import desktopticker/model
import desktopticker/tickerlayout

suite "segmentAt":
  # Two headline segments with gaps in between (and after, before the
  # loop wraps back to the start) -- models the real layout, where
  # consecutive segments are separated by the drawn separator dot rather
  # than butting up against each other.
  let h1 = Headline(title: "First")
  let h2 = Headline(title: "Second")
  let segs = @[
    Segment(headline: h1, startX: 0, endX: 10),
    Segment(headline: h2, startX: 20, endX: 35),
  ]
  const TotalWidth = 50 # trailing gap 35..50 before it loops back to 0

  test "x inside the first segment":
    check segmentAt(segs, TotalWidth, 0, 5).headline.title == "First"

  test "x inside the second segment":
    check segmentAt(segs, TotalWidth, 0, 25).headline.title == "Second"

  test "x in the gap between segments returns an empty Segment":
    let seg = segmentAt(segs, TotalWidth, 0, 15)
    check seg.headline.title.len == 0

  test "x in the trailing gap before the loop wraps returns an empty Segment":
    let seg = segmentAt(segs, TotalWidth, 0, 45)
    check seg.headline.title.len == 0

  test "x past totalWidth wraps via mod back to the correct segment":
    # 55 mod 50 == 5, same as the "inside first segment" case above.
    check segmentAt(segs, TotalWidth, 0, 55).headline.title == "First"

  test "scrollX larger than x still resolves correctly (negative contentX fixup)":
    # (5 - 30) mod 50 == -25, which the `if contentX < 0` branch turns
    # into 25 -- inside the second segment.
    check segmentAt(segs, TotalWidth, 30, 5).headline.title == "Second"

  test "totalWidth <= 0 returns an empty Segment unconditionally":
    let seg = segmentAt(segs, 0, 0, 5)
    check seg.headline.title.len == 0

  test "empty segments list returns an empty Segment unconditionally":
    let seg = segmentAt(@[], TotalWidth, 0, 5)
    check seg.headline.title.len == 0
