import std/[unittest, times, strutils]
import midashigawa/model
import midashigawa/tickerlayout

suite "tickerlayout.formatAddedTime":
  test "pads single-digit hour and minute":
    let t = dateTime(2024, mJan, 1, 5, 3, 0, zone = local()).toTime()
    check formatAddedTime(t) == "05:03"

  test "formats a typical afternoon time":
    let t = dateTime(2024, mJan, 1, 16, 23, 0, zone = local()).toTime()
    check formatAddedTime(t) == "16:23"

  test "midnight":
    let t = dateTime(2024, mJan, 1, 0, 0, 0, zone = local()).toTime()
    check formatAddedTime(t) == "00:00"

suite "tickerlayout.headlineKey":
  test "prefers the link when present (no guid)":
    let h = Headline(link: "https://example.com/a", feedTitle: "Feed", title: "Title")
    check headlineKey(h) == "https://example.com/a"

  test "guid takes priority over link":
    let h = Headline(link: "https://example.com/a", guid: "guid-1", feedUrl: "https://feed.example/rss")
    check headlineKey(h) == "https://feed.example/rss#guid-1"

  test "guid is namespaced by feedUrl so identical guids in different feeds don't collide":
    let a = Headline(guid: "same-id", feedUrl: "https://feed-a.example/rss")
    let b = Headline(guid: "same-id", feedUrl: "https://feed-b.example/rss")
    check headlineKey(a) != headlineKey(b)

  test "link is NOT namespaced by feedUrl -- identical links across feeds still dedupe together":
    let a = Headline(link: "https://example.com/a", feedUrl: "https://feed-a.example/rss")
    let b = Headline(link: "https://example.com/a", feedUrl: "https://feed-b.example/rss")
    check headlineKey(a) == headlineKey(b)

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
    let a = Headline(feedUrl: "https://feed.example/rss", title: "Title", summary: "Body")
    let b = Headline(feedUrl: "https://feed.example/rss", title: "Title", summary: "Body")
    let c = Headline(feedUrl: "https://other.example/rss", title: "Title", summary: "Body")
    check headlineKey(a) == headlineKey(b) # deterministic for identical content
    check headlineKey(a) != headlineKey(c) # namespaced by feedUrl
    check headlineKey(a).startsWith("https://feed.example/rss#")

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

suite "tickerlayout.resampleRow":
  proc px(blue: uint32): uint32 = 0xFF000000'u32 or blue

  proc sample(src: seq[uint32], dstLen, startCol: int, weight: uint32): seq[uint32] =
    var s = src
    result = newSeq[uint32](dstLen)
    resampleRow(cast[ptr UncheckedArray[uint32]](addr s[0]), s.len,
                cast[ptr UncheckedArray[uint32]](addr result[0]), dstLen, startCol, weight)

  test "weight 0 copies pixels and wraps around the strip end":
    check sample(@[px(1), px(2), px(3)], 5, 2, 0) == @[px(3), px(1), px(2), px(3), px(1)]

  test "a negative start column wraps":
    check sample(@[px(1), px(2), px(3)], 2, -1, 0) == @[px(3), px(1)]

  test "half weight averages every channel with the next pixel":
    check sample(@[0xFF000000'u32, 0xFFFFFFFF'u32], 1, 0, 128) == @[0xFF7F7F7F'u32]

  test "blending at the wrap seam uses the strip's first pixel":
    check sample(@[px(0), px(200)], 1, 1, 128) == @[px(100)]

  test "alpha is forced opaque":
    check lerpPixel(0x00000010'u32, 0x00000010'u32, 0) == 0xFF000010'u32

suite "tickerlayout.applyBackgroundOpacity":
  const bgRGB = 0x00141414'u32   # matches BgColor in tickerwindow.nim, minus its alpha byte
  const textRGB = 0x00F0F0F0'u32 # an arbitrary non-background color

  proc apply(pixels: seq[uint32], opacity: uint8): seq[uint32] =
    result = pixels
    applyBackgroundOpacity(cast[ptr UncheckedArray[uint32]](addr result[0]),
                           result.len, bgRGB, opacity)

  test "a background pixel is premultiplied and gets the given alpha":
    let got = apply(@[0xFF000000'u32 or bgRGB], 128)[0]
    check (got shr 24) == 128'u32
    check (got and 0xFF) == (0x14'u32 * 128) div 255       # blue
    check ((got shr 8) and 0xFF) == (0x14'u32 * 128) div 255  # green
    check ((got shr 16) and 0xFF) == (0x14'u32 * 128) div 255 # red

  test "full opacity leaves a background pixel exactly as-is":
    check apply(@[0xFF000000'u32 or bgRGB], 255) == @[0xFF000000'u32 or bgRGB]

  test "zero opacity makes a background pixel fully transparent":
    check (apply(@[0xFF000000'u32 or bgRGB], 0)[0] shr 24) == 0'u32

  test "a non-background pixel stays fully opaque at any opacity":
    for opacity in [0'u8, 1'u8, 128'u8, 255'u8]:
      check apply(@[0xFF000000'u32 or textRGB], opacity) == @[0xFF000000'u32 or textRGB]

suite "tickerlayout.sameLayout":
  proc seg(key: string, startX, endX: int): Segment =
    Segment(key: key, startX: startX, prefixEndX: startX, endX: endX, displayTitle: key)

  let base = @[seg("a", 0, 90), seg("b", 100, 190)]

  test "identical layouts match":
    check sameLayout(base, @[seg("a", 0, 90), seg("b", 100, 190)])

  test "a different width, key, count or new-flag does not":
    check not sameLayout(base, @[seg("a", 0, 95), seg("b", 105, 195)])
    check not sameLayout(base, @[seg("a", 0, 90), seg("c", 100, 190)])
    check not sameLayout(base, @[seg("a", 0, 90)])
    var flagged = @[seg("a", 0, 90), seg("b", 100, 190)]
    flagged[1].headline.isNew = true
    check not sameLayout(base, flagged)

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
