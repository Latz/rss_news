## Pure ticker-layout logic: the headline segment shape and the wraparound
## hit-testing/dedup-key/scroll-anchoring math the ticker window
## (tickerwindow/) uses. Deliberately free of Win32 (only depends on ./model)
## so it is testable on its own -- see tests/test_tickerlayout.nim.

import std/math
import ./model
import midashigawa_common/tickerlayout

export tickerlayout # headlineKey, firstVisibleIndex, segmentIndexAt, formatAddedTime: shared with Wayland

type
  Segment* = object
    headline*:    Headline
    prefixText*:  string   # bold "<feed title>: " prefix, empty if the feed has none
    displayTitle*: string  # headline.title, or with a debug age suffix under -d:dtDebugAge
    startX*:      int
    prefixEndX*:  int      # where the bold prefix ends and the regular title begins
    endX*:        int
    prefixWidth*: float    # pixel width of prefixText (cached to avoid per-frame measurement)
    titleWidth*:  float    # pixel width of displayTitle (cached)
    key*:         string   # headlineKey(headline), cached so hover/draw never re-parse the link
    prefixW*:     seq[uint16] # NUL-terminated UTF-16 of prefixText (see toUtf16Z)
    titleW*:      seq[uint16] # NUL-terminated UTF-16 of displayTitle

proc toUtf16Z*(text: string): seq[uint16] =
  ## NUL-terminated UTF-16 copy of `s`, built once per layout so drawing
  ## doesn't convert every frame. A plain seq rather than WideCStringObj,
  ## which can't be copied and so can't live in a copyable Segment.
  let wide = newWideCString(text)
  result = newSeq[uint16](wide.len + 1)
  for i in 0 ..< wide.len:
    result[i] = cast[uint16](wide[i])

proc sameLayout*(left, right: seq[Segment]): bool =
  ## True when both layouts draw identically in position/text, so a new
  ## segment list can be swapped in without moving the scroll position or
  ## dropping the render thread's cached text layouts. headline.isNew is
  ## deliberately excluded: it only picks a draw-time brush color (see
  ## render.nim), never geometry, so its near-constant flipping between
  ## refreshes must not count as a layout change.
  if left.len != right.len: return false
  for idx in 0 ..< left.len:
    if left[idx].key != right[idx].key or left[idx].startX != right[idx].startX or
       left[idx].prefixEndX != right[idx].prefixEndX or left[idx].endX != right[idx].endX or
       left[idx].prefixText != right[idx].prefixText or left[idx].displayTitle != right[idx].displayTitle:
      return false
  true

proc anchoredScrollX*(oldSegs: seq[Segment], oldTotal: int, oldScroll: float,
                      newSegs: seq[Segment], newTotal: int): float =
  ## Scroll offset for newSegs that keeps the headline at the ticker's left
  ## edge exactly where it is (including how far into it -- or, inside a
  ## separator gap, how far before it -- the edge sits). If that headline was
  ## removed (e.g. aged out in "remove old items" mode), the next headline in
  ## the old order that still exists moves to the edge instead, so the ticker
  ## carries on rather than restarting. Returns 0 only when none survived.
  if oldTotal <= 0 or newTotal <= 0 or oldSegs.len == 0: return 0.0
  let edgeContentX = floorMod(-oldScroll, oldTotal.float)   # content x at the left edge
  var anchor = firstVisibleIndex(oldSegs, int(floor(edgeContentX)))
  let offset =
    if anchor < oldSegs.len: edgeContentX - oldSegs[anchor].startX.float
    else: edgeContentX - float(oldTotal + oldSegs[0].startX) # gap after the last one
  if anchor >= oldSegs.len: anchor = 0
  for step in 0 ..< oldSegs.len:
    let key = oldSegs[(anchor + step) mod oldSegs.len].key
    for seg in newSegs:
      if seg.key == key:
        let edgeOffset = if step == 0: offset else: 0.0   # a successor starts right at the edge
        return -floorMod(seg.startX.float + edgeOffset, newTotal.float)
  0.0
