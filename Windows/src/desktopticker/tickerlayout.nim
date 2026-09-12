## Pure ticker-layout logic: the headline segment shape and the wraparound
## hit-testing/dedup-key math that TickerWidget (tickerwindow.nim) uses.
## Deliberately kept Qt-free (only depends on ./model) so it's testable
## without the Qt toolchain -- see tests/test_tickerlayout.nim.

import std/[strutils, times]
import ./model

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

proc formatAge*(d: Duration): string =
  ## Renders a duration as "hh:mm", e.g. an item 2h15m old -> "02:15".
  let totalMinutes = d.inMinutes
  let hours = totalMinutes div 60
  let minutes = totalMinutes mod 60
  result = align($hours, 2, '0') & ":" & align($minutes, 2, '0')

proc headlineKey*(h: Headline): string =
  ## Identity used to detect "seen before" across refreshes. Falls back to
  ## feed+title when a link is missing rather than leaving the item
  ## unidentifiable (which would make it look "new" on every refresh).
  if h.link.len > 0: h.link else: h.feedTitle & "|" & h.title

proc firstVisibleIndex*(segments: seq[Segment], minEndX: int): int =
  ## Index of the first segment whose endX > minEndX, found by binary
  ## search over the monotonically increasing endX values built by
  ## rebuildSegments. Used to skip straight to the first on-screen segment
  ## in paintEvent's draw loop instead of scanning every segment every
  ## frame. Returns segments.len if every segment ends at or before minEndX.
  var lo = 0
  var hi = segments.len
  while lo < hi:
    let mid = (lo + hi) div 2
    if segments[mid].endX <= minEndX:
      lo = mid + 1
    else:
      hi = mid
  result = lo

proc tooltipHeight*(measuredTextHeight, chromePx, minHeight, maxHeight: int): int =
  ## Height for the hover-summary popup: the wrapped text's measured height
  ## plus chrome (padding+border) on both top and bottom, clamped so it
  ## never shrinks below a floor (a one-word summary shouldn't collapse) or
  ## grows past the 16:9 cap (see TooltipHeight in tickerwindow.nim).
  clamp(measuredTextHeight + 2 * chromePx, minHeight, maxHeight)

proc segmentAt*(segments: seq[Segment], totalWidth, scrollX, x: int): Segment =
  ## Finds which headline (if any) is under widget-local x, given the
  ## current scroll offset. The ticker loops the whole segment list end to
  ## end, so x is wrapped into [0, totalWidth) with `mod` first -- this is
  ## what makes hovering/clicking work correctly on the second, looped-back
  ## copy drawn in paintEvent, not just the first. Returns a zero-value
  ## Segment (empty headline) when nothing matches, which callers check via
  ## `.headline.title.len > 0` / `.headline.link.len > 0`.
  if totalWidth <= 0 or segments.len == 0:
    return Segment()
  var contentX = (x - scrollX) mod totalWidth
  if contentX < 0:
    contentX += totalWidth
  for seg in segments:
    if contentX >= seg.startX and contentX < seg.endX:
      return seg
  return Segment()
