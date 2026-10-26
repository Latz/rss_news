## Pure ticker-layout logic: the headline segment shape and the wraparound
## hit-testing/dedup-key/scroll-anchoring math the ticker window
## (tickerwindow/) uses. Deliberately free of Win32 (only depends on ./model)
## so it is testable on its own -- see tests/test_tickerlayout.nim.

import std/[strutils, times, hashes, uri, math]
import ./model
import ./timefmt

type
  Segment* = object
    ## One headline laid out on the scrolling strip: its text, x-range and cached
    ## measurements. All x values are in strip coordinates (0 = start of the first headline).
    headline*:    Headline
    prefixText*:  string   # bold "<feed title>: " prefix, empty if the feed has none
    displayTitle*: string  # headline.title, or with a debug age suffix under -d:infoDebugAge
    startX*:      int      # left edge of the prefix
    prefixEndX*:  int      # where the bold prefix ends and the regular title begins
    endX*:        int      # right edge of the title (the separator gap follows)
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

proc formatAddedTime*(time: Time): string =
  ## Renders the local clock time a headline was first seen, e.g. "16:23".
  formatLocalClock(time)

proc normalizeLink(link: string): string =
  ## Light, conservative URL normalization for dedup purposes: strips a
  ## #fragment and one trailing slash, lowercases scheme+host only (path and
  ## query stay case-sensitive -- some servers do treat paths that way).
  ## Deliberately does NOT strip tracking query params (utm_* etc.) -- a
  ## much larger and more failure-prone scope than this needs to cover.
  if link.len == 0:
    return link
  try:
    var parsedUri = parseUri(link)
    parsedUri.scheme = parsedUri.scheme.toLowerAscii()
    parsedUri.hostname = parsedUri.hostname.toLowerAscii()
    parsedUri.anchor = ""
    if parsedUri.path.len > 1 and parsedUri.path[^1] == '/':
      parsedUri.path = parsedUri.path[0 ..< ^1]
    $parsedUri
  except ValueError:
    link

proc headlineKey*(h: Headline): string =
  ## Identity used to detect "seen before" across refreshes, in priority
  ## order:
  ##  1. guid/id -- namespaced by feedUrl, since RSS/Atom only guarantee
  ##     guid uniqueness WITHIN a feed, not globally.
  ##  2. normalized link -- NOT namespaced by feedUrl, preserving the
  ##     existing behavior where two different feeds linking to the
  ##     identical article URL dedupe together.
  ##  3. content hash of title+summary -- namespaced by feedUrl (a hash
  ##     collision across unrelated feeds isn't inherently meaningful),
  ##     used only when neither guid nor link is available, so the item
  ##     isn't left unidentifiable (which would make it look "new" on
  ##     every refresh).
  if h.guid.len > 0:
    h.feedUrl & "#" & h.guid
  elif h.link.len > 0:
    normalizeLink(h.link)
  else:
    h.feedUrl & "#" & $hash(h.title & "\n" & h.summary)

proc firstVisibleIndex*(segments: seq[Segment], minEndX: int): int =
  ## Index of the first segment whose endX > minEndX, found by binary
  ## search over the monotonically increasing endX values built by
  ## buildSegments. Used to skip straight to the first on-screen segment in
  ## the draw loop (and for hit-testing) instead of scanning every segment
  ## every frame. Returns segments.len if every segment ends at or before
  ## minEndX.
  # standard lower-bound binary search on endX
  var low = 0
  var high = segments.len
  while low < high:
    let middle = (low + high) div 2
    if segments[middle].endX <= minEndX:
      low = middle + 1
    else:
      high = middle
  result = low

proc segmentIndexAt*(segments: seq[Segment], totalWidth, scrollX, x: int): int =
  ## Index of the headline segment under widget-local x, given the current
  ## scroll offset, or -1 when nothing matches (e.g. a separator gap). The
  ## ticker loops the whole segment list end to end, so x is wrapped into
  ## [0, totalWidth) with `mod` first -- this is what makes hovering/clicking
  ## work on the second, looped-back copy too. Binary search via
  ## firstVisibleIndex, since endX increases monotonically.
  if totalWidth <= 0 or segments.len == 0:
    return -1
  # widget x -> content x: undo the scroll offset, then wrap into one pass
  var contentX = (x - scrollX) mod totalWidth
  if contentX < 0:
    contentX += totalWidth
  let idx = firstVisibleIndex(segments, contentX)   # first segment ending right of the point
  # a hit only if the point is also right of its start (else it is in the gap before it)
  if idx < segments.len and contentX >= segments[idx].startX: idx else: -1

proc sameLayout*(left, right: seq[Segment]): bool =
  ## True when both layouts draw identically in position/text, so a new
  ## segment list can be swapped in without moving the scroll position or
  ## dropping the render thread's cached text layouts. headline.isNew is
  ## deliberately excluded: it only picks a draw-time brush color (see
  ## render.nim), never geometry, so its near-constant flipping between
  ## refreshes must not count as a layout change.
  if left.len != right.len: return false
  # compare identity and geometry/text of every segment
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
  # how far the edge sits past the anchor's start (negative inside a gap before it)
  let offset =
    if anchor < oldSegs.len: edgeContentX - oldSegs[anchor].startX.float
    else: edgeContentX - float(oldTotal + oldSegs[0].startX) # gap after the last one
  if anchor >= oldSegs.len: anchor = 0
  # walk forward from the anchor until a headline that still exists is found
  for step in 0 ..< oldSegs.len:
    let key = oldSegs[(anchor + step) mod oldSegs.len].key
    for seg in newSegs:
      if seg.key == key:
        let edgeOffset = if step == 0: offset else: 0.0   # a successor starts right at the edge
        return -floorMod(seg.startX.float + edgeOffset, newTotal.float)
  0.0

proc glowAlpha*(elapsedMs, totalMs: int64): float32 =
  ## Opacity (0..1) of the alert edge-glow `elapsedMs` after it started: fades
  ## in over the first 15% of `totalMs`, holds, fades out over the last 40%;
  ## 0 outside [0, totalMs].
  if totalMs <= 0 or elapsedMs < 0 or elapsedMs >= totalMs: return 0
  let progress = elapsedMs.float32 / totalMs.float32
  if progress < 0.15: progress / 0.15
  elif progress > 0.6: (1.0 - progress) / 0.4
  else: 1.0
