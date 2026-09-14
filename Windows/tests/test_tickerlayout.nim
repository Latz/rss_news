import std/[unittest, times]
import desktopticker/model
import desktopticker/tickerlayout

suite "tickerlayout.formatAge":
  test "zero duration":
    check formatAge(initDuration(seconds = 0)) == "00:00"

  test "minutes under an hour":
    check formatAge(initDuration(minutes = 45)) == "00:45"

  test "exactly one hour":
    check formatAge(initDuration(minutes = 60)) == "01:00"

  test "hours and minutes":
    check formatAge(initDuration(minutes = 75)) == "01:15"

  test "hours past 24 are not wrapped into days":
    check formatAge(initDuration(hours = 25)) == "25:00"

  test "sub-minute durations floor to zero minutes":
    check formatAge(initDuration(seconds = 30)) == "00:00"

suite "tickerlayout.headlineKey":
  test "prefers the link when present":
    let h = Headline(link: "https://example.com/a", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "https://example.com/a"

  test "falls back to feedTitle|title when link is missing":
    let h = Headline(link: "", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "Feed|Title"

  test "falls back key is empty|empty when both are blank":
    let h = Headline(link: "", feedTitle: "", title: "")
    check headlineKey(h) == "|"

suite "tickerlayout.firstVisibleIndex":
  let segs = @[
    Segment(startX: 0,  endX: 10),
    Segment(startX: 10, endX: 20),
    Segment(startX: 20, endX: 30),
    Segment(startX: 30, endX: 40),
    Segment(startX: 40, endX: 50),
  ]

  test "empty segments returns 0":
    check firstVisibleIndex(@[], 100) == 0

  test "minEndX before everything returns the first segment":
    check firstVisibleIndex(segs, -1) == 0

  test "minEndX mid-way returns the first segment ending after it":
    check firstVisibleIndex(segs, 25) == 2

  test "minEndX exactly on a boundary skips past it (endX is exclusive)":
    check firstVisibleIndex(segs, 20) == 2

  test "minEndX at or past the last segment's endX returns segments.len":
    check firstVisibleIndex(segs, 50) == segs.len
    check firstVisibleIndex(segs, 1000) == segs.len

suite "tickerlayout.tooltipHeight":
  test "measured height within bounds is used as-is":
    check tooltipHeight(100, 10, 50, 300) == 120

  test "clamps up to the minimum":
    check tooltipHeight(0, 5, 50, 300) == 50

  test "clamps down to the maximum":
    check tooltipHeight(1000, 10, 50, 300) == 300

  test "exactly at the minimum boundary":
    check tooltipHeight(30, 10, 50, 300) == 50

suite "tickerlayout.segmentAt":
  proc seg(title: string, startX, endX: int): Segment =
    Segment(headline: Headline(title: title), startX: startX, endX: endX)

  let segs = @[
    seg("first",  0, 100),
    seg("second", 100, 250),
  ]
  const totalWidth = 250

  test "zero or negative totalWidth returns an empty segment":
    check segmentAt(segs, 0, 0, 50).headline.title.len == 0
    check segmentAt(segs, -1, 0, 50).headline.title.len == 0

  test "empty segments returns an empty segment":
    check segmentAt(@[], totalWidth, 0, 50).headline.title.len == 0

  test "finds the segment under x with no scroll":
    check segmentAt(segs, totalWidth, 0, 50).headline.title == "first"
    check segmentAt(segs, totalWidth, 0, 150).headline.title == "second"

  test "boundary between segments belongs to the next one (startX inclusive)":
    check segmentAt(segs, totalWidth, 0, 100).headline.title == "second"

  test "wraps around past totalWidth into the looped copy":
    check segmentAt(segs, totalWidth, 0, 300).headline.title == "first" # 300 mod 250 = 50

  test "accounts for scroll offset":
    check segmentAt(segs, totalWidth, 20, 20).headline.title == "first" # contentX = 0

  test "negative wrapped x (scrolled past origin) still resolves":
    check segmentAt(segs, totalWidth, 0, -10).headline.title == "second" # -10 mod 250 -> 240

  test "x with no matching segment returns an empty segment":
    check segmentAt(@[seg("only", 0, 10)], 250, 0, 50).headline.title.len == 0
