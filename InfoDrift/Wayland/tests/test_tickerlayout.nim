## Tests for tickerlayout.nim's wraparound hit-testing and dedup-key
## derivation. Plain `import`, not `include` -- unlike fetcher.nim's
## private helpers, everything here is genuinely exported (tickerwindow.nim
## needs it from a separate module too), and the module is Qt-free by
## design, so no Qt toolchain is needed to compile or run this.

import std/[unittest, times]
import desktopticker/model
import desktopticker/tickerlayout

suite "headlineKey":
  test "uses the link when present":
    let h = Headline(link: "https://example.com/1", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "https://example.com/1"

  test "falls back to feedTitle|title when link is empty":
    let h = Headline(link: "", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "Feed|Title"

  test "falls back to |title when both link and feedTitle are empty":
    let h = Headline(link: "", feedTitle: "", title: "Title")
    check headlineKey(h) == "|Title"

suite "firstVisibleIndex":
  let h1 = Headline(title: "First")
  let h2 = Headline(title: "Second")
  let h3 = Headline(title: "Third")
  let segs = @[
    Segment(headline: h1, startX: 0, endX: 10),
    Segment(headline: h2, startX: 20, endX: 35),
    Segment(headline: h3, startX: 45, endX: 60),
  ]

  test "minEndX before everything returns index 0":
    check firstVisibleIndex(segs, -5) == 0

  test "minEndX inside a segment's span returns that segment's index":
    check firstVisibleIndex(segs, 25) == 1

  test "minEndX exactly at a segment's endX skips past it":
    check firstVisibleIndex(segs, 10) == 1

  test "minEndX past every segment returns segments.len":
    check firstVisibleIndex(segs, 1000) == 3

  test "empty segments list returns 0":
    check firstVisibleIndex(@[], 5) == 0

suite "tooltipHeight":
  test "text shorter than the cap shrinks the box":
    check tooltipHeight(50, 11, 50, 225) == 72

  test "text at the cap fits exactly":
    check tooltipHeight(203, 11, 50, 225) == 225

  test "text over the cap clamps to maxHeight":
    check tooltipHeight(1000, 11, 50, 225) == 225

  test "near-zero text is floored at minHeight":
    check tooltipHeight(0, 11, 50, 225) == 50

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

suite "formatAge":
  test "zero duration":
    check formatAge(initDuration(seconds = 0)) == "00:00"

  test "sub-hour duration":
    check formatAge(initDuration(minutes = 9)) == "00:09"

  test "multi-hour duration":
    check formatAge(initDuration(hours = 2, minutes = 15)) == "02:15"

  test "double-digit hours":
    check formatAge(initDuration(hours = 27, minutes = 5)) == "27:05"
