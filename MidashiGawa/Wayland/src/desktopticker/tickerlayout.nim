## Pure ticker-layout logic: the headline segment shape and the hit-testing
## that TickerWidget (tickerwindow.nim) uses. Deliberately kept Qt-free so it
## is testable without the Qt toolchain -- see tests/test_tickerlayout.nim.
## The dedup key, binary search, formatters and tooltip sizing are shared with
## the Windows version: midashigawa_common/tickerlayout.

import ./model
import midashigawa_common/tickerlayout

export tickerlayout # headlineKey, firstVisibleIndex, tooltipHeight, formatAge

type
  Segment* = object
    headline*: Headline
    prefixText*: string # bold "<feed title>: " prefix, empty if the feed has none
    displayTitle*: string # headline.title, or with a debug age suffix under -d:dtDebugAge
    startX*: int
    prefixEndX*: int # where the bold prefix ends and the regular title begins
    endX*: int

proc segmentAt*(segments: seq[Segment], totalWidth, scrollX, x: int): Segment =
  ## The segment under widget-local x for the current scroll offset (the strip
  ## loops, see segmentIndexAt), or a zero-value Segment (empty headline) when
  ## nothing matches, which callers check via `.headline.title.len > 0` /
  ## `.headline.link.len > 0`.
  let idx = segmentIndexAt(segments, totalWidth, scrollX, x)
  if idx >= 0: segments[idx] else: Segment()
