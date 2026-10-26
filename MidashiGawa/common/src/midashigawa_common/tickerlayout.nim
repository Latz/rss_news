## Pure ticker-layout logic shared by both MidashiGawa programs: binary search
## and hit-testing over a looping list of headline segments, and the small
## time/size formatters. Free of any GUI toolkit. The segment
## type itself is the app's (it carries toolkit-specific drawing caches); the
## generic procs only need `startX` and `endX` on it.

import std/[strutils, times]
import feedcore/identity
import ./model

export identity.headlineKey # the dedup key, same for every article type

proc formatAddedTime*(time: Time): string =
  ## The local clock time a headline was first seen, e.g. "16:23".
  time.local().format("HH:mm")

proc formatAge*(age: Duration): string =
  ## A duration as "hh:mm", e.g. an item 2h15m old -> "02:15".
  let totalMinutes = age.inMinutes
  align($(totalMinutes div 60), 2, '0') & ":" & align($(totalMinutes mod 60), 2, '0')

proc tooltipHeight*(measuredTextHeight, chromePx, minHeight, maxHeight: int): int =
  ## Height for the hover-summary popup: the wrapped text plus chrome (padding
  ## and border) top and bottom, clamped to a floor and a cap.
  clamp(measuredTextHeight + 2 * chromePx, minHeight, maxHeight)

proc firstVisibleIndex*[S](segments: seq[S], minEndX: int): int =
  ## Index of the first segment whose endX > minEndX, by binary search over the
  ## monotonically increasing endX values. segments.len if none.
  var low = 0
  var high = segments.len
  while low < high:
    let middle = (low + high) div 2
    if segments[middle].endX <= minEndX:
      low = middle + 1
    else:
      high = middle
  low

proc segmentIndexAt*[S](segments: seq[S], totalWidth, scrollX, x: int): int =
  ## Index of the segment under widget-local x for the current scroll offset,
  ## or -1 (e.g. in a separator gap). The ticker loops the list end to end, so
  ## x is wrapped into [0, totalWidth) first -- hovering works on the looped copy too.
  if totalWidth <= 0 or segments.len == 0:
    return -1
  var contentX = (x - scrollX) mod totalWidth
  if contentX < 0:
    contentX += totalWidth
  let idx = firstVisibleIndex(segments, contentX)
  if idx < segments.len and contentX >= segments[idx].startX: idx else: -1
