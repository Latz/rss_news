import std/[times, strutils]
import unittest2
import midashigawa_common/[model, tickerlayout, ageconfig]

type Segment = object
  startX, endX: int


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
    check firstVisibleIndex(newSeq[Segment](), 100) == 0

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
    check segmentIndexAt(newSeq[Segment](), totalWidth, 0, 50) == -1
    check segmentIndexAt(segs, 0, 0, 50) == -1


suite "tickerlayout.tooltipHeight":
  test "text shorter than the cap shrinks the box":
    check tooltipHeight(40, 8, 30, 200) == 56
  test "text over the cap clamps to maxHeight":
    check tooltipHeight(500, 8, 30, 200) == 200
  test "near-zero text is floored at minHeight":
    check tooltipHeight(0, 2, 30, 200) == 30

suite "tickerlayout.formatAge":
  test "zero duration":
    check formatAge(initDuration()) == "00:00"
  test "sub-hour duration":
    check formatAge(initDuration(minutes = 7)) == "00:07"
  test "multi-hour duration":
    check formatAge(initDuration(hours = 2, minutes = 15)) == "02:15"
  test "double-digit hours":
    check formatAge(initDuration(hours = 12, minutes = 30)) == "12:30"

suite "ageconfig":
  type Cfg = object
    ageBasis: string
    removeOldItems: bool
    oldAfterDays, oldAfterHours: int
  test "days and hours combine into seconds":
    check configuredMaxAgeSeconds(2, 3) == 2 * 86400 + 3 * 3600
    check configuredMaxAgeSeconds(0, 0) == 0
  test "remove mode and dim mode are mutually exclusive":
    check removeAfterSeconds(true, 600) == 600 and dimOldAfterSeconds(true, 600) == 0
    check removeAfterSeconds(false, 600) == 0 and dimOldAfterSeconds(false, 600) == 600
  test "ageSettingsChanged looks at the four age fields only":
    let base = Cfg(ageBasis: "added", oldAfterDays: 1)
    check not ageSettingsChanged(base, base)
    check ageSettingsChanged(base, Cfg(ageBasis: "published", oldAfterDays: 1))
    check ageSettingsChanged(base, Cfg(ageBasis: "added", oldAfterDays: 1, removeOldItems: true))
    check ageSettingsChanged(base, Cfg(ageBasis: "added", oldAfterDays: 2))
    check ageSettingsChanged(base, Cfg(ageBasis: "added", oldAfterDays: 1, oldAfterHours: 1))
