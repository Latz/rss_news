import std/[unittest, times, strutils]
import infodrift/model
import infodrift/tickerlayout

suite "tickerlayout.formatAddedTime":
  test "pads single-digit hour and minute":
    let time = dateTime(2024, mJan, 1, 5, 3, 0, zone = local()).toTime()
    check formatAddedTime(time) == "05:03"

  test "formats a typical afternoon time":
    let time = dateTime(2024, mJan, 1, 16, 23, 0, zone = local()).toTime()
    check formatAddedTime(time) == "16:23"

  test "midnight":
    let time = dateTime(2024, mJan, 1, 0, 0, 0, zone = local()).toTime()
    check formatAddedTime(time) == "00:00"

suite "tickerlayout.headlineKey":
  test "prefers the link when present (no guid)":
    let h = Headline(link: "https://example.com/a", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "https://example.com/a"

  test "guid takes priority over link":
    let h = Headline(link: "https://example.com/a", guid: "guid-1", feedUrl: "https://feed.example/rss")
    check headlineKey(h) == "https://feed.example/rss#guid-1"

  test "guid is namespaced by feedUrl so identical guids in different feeds don't collide":
    let headlineA = Headline(guid: "same-id", feedUrl: "https://feed-a.example/rss")
    let headlineB = Headline(guid: "same-id", feedUrl: "https://feed-b.example/rss")
    check headlineKey(headlineA) != headlineKey(headlineB)

  test "link is NOT namespaced by feedUrl -- identical links across feeds still dedupe together":
    let headlineA = Headline(link: "https://example.com/a", feedUrl: "https://feed-a.example/rss")
    let headlineB = Headline(link: "https://example.com/a", feedUrl: "https://feed-b.example/rss")
    check headlineKey(headlineA) == headlineKey(headlineB)

  test "link fragment is stripped":
    let h = Headline(link: "https://example.com/a#section")
    check headlineKey(h) == "https://example.com/a"

  test "a single trailing slash is stripped from the link":
    let h = Headline(link: "https://example.com/a/")
    check headlineKey(h) == "https://example.com/a"

  test "link scheme and host case are normalized, path case is preserved":
    let h = Headline(link: "HTTPS://Example.COM/A")
    check headlineKey(h) == "https://example.com/A"

  test "falls back to a feedUrl-namespaced content hash when both guid and link are blank":
    let headlineA = Headline(feedUrl: "https://feed.example/rss", title: "Title", summary: "Body")
    let headlineB = Headline(feedUrl: "https://feed.example/rss", title: "Title", summary: "Body")
    let otherHeadline = Headline(feedUrl: "https://other.example/rss", title: "Title", summary: "Body")
    check headlineKey(headlineA) == headlineKey(headlineB) # deterministic for identical content
    check headlineKey(headlineA) != headlineKey(otherHeadline) # namespaced by feedUrl
    check headlineKey(headlineA).startsWith("https://feed.example/rss#")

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

suite "tickerlayout.segmentIndexAt":
  # 10px gaps between segments model the separator dots
  let segs = @[
    Segment(startX: 0,   endX: 90),
    Segment(startX: 100, endX: 190),
    Segment(startX: 200, endX: 290),
    Segment(startX: 300, endX: 390),
  ]
  const totalWidth = 400

  test "finds every segment, including both edges":
    check segmentIndexAt(segs, totalWidth, 0, 0) == 0
    check segmentIndexAt(segs, totalWidth, 0, 150) == 1
    check segmentIndexAt(segs, totalWidth, 0, 200) == 2
    check segmentIndexAt(segs, totalWidth, 0, 389) == 3

  test "a separator gap matches nothing":
    check segmentIndexAt(segs, totalWidth, 0, 95) == -1
    check segmentIndexAt(segs, totalWidth, 0, 395) == -1

  test "wraps around and applies the scroll offset":
    check segmentIndexAt(segs, totalWidth, 0, 410) == 0
    check segmentIndexAt(segs, totalWidth, -100, 50) == 1 # contentX = 150
    check segmentIndexAt(segs, totalWidth, 0, -50) == 3   # -50 wraps to 350

  test "empty segments or non-positive width returns -1":
    check segmentIndexAt(@[], totalWidth, 0, 50) == -1
    check segmentIndexAt(segs, 0, 0, 50) == -1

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

suite "tickerlayout.glowAlpha":
  test "zero before start, after end and for an empty duration":
    check glowAlpha(-1, 1000) == 0
    check glowAlpha(1000, 1000) == 0
    check glowAlpha(5, 0) == 0

  test "fades in, holds, fades out":
    check glowAlpha(75, 1000) > 0.49 and glowAlpha(75, 1000) < 0.51
    check glowAlpha(400, 1000) == 1.0
    check glowAlpha(800, 1000) > 0.49 and glowAlpha(800, 1000) < 0.51
