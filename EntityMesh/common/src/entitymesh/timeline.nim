## The time range of the headlines (the timeline strip): pure logic, no UI. Ages are whole days back from now (0 = the
## last 24 h), the range holds both ends; the strip has `n` day columns, the oldest on the left, today on the right.
import std/[times, strformat]

type
  TimeRange* = object
    ageMin*, ageMax*: int      ## the newer / the older end, in days (0 <= ageMin <= ageMax < n)
  DragMode* = enum dmNew, dmLeft, dmRight, dmMove

const HandleZone* = 7'f32      ## px either side of an end of the range that grab it

proc fullRange*(n: int): TimeRange = TimeRange(ageMin: 0, ageMax: max(0, n - 1))

proc isFull*(range: TimeRange, n: int): bool = range.ageMin <= 0 and range.ageMax >= n - 1

proc ageOf*(timestamp, now: int64): int =
  ## Whole days between `ts` and `now` (the same bucketing as the SQL of store.articlesPerDay); the future counts as today.
  if now > timestamp: int((now - timestamp) div 86400) else: 0

proc inRange*(timestamp, now: int64, range: TimeRange): bool =
  let age = ageOf(timestamp, now)
  age >= range.ageMin and age <= range.ageMax

proc presetRange*(idx, n: int): TimeRange =
  ## 0: the last 24 h, 1: 7 days, 2: 30 days, else everything.
  case idx
  of 0: TimeRange(ageMin: 0, ageMax: 0)
  of 1: TimeRange(ageMin: 0, ageMax: min(6, n - 1))
  of 2: TimeRange(ageMin: 0, ageMax: min(29, n - 1))
  else: fullRange(n)

proc clampRange*(range: TimeRange, n: int): TimeRange =
  let high = max(0, n - 1)
  result.ageMin = clamp(range.ageMin, 0, high)
  result.ageMax = clamp(max(range.ageMax, result.ageMin), 0, high)

proc dayAt*(x, x0, w: float32, n: int): int =
  ## The age (days) of the column under x (clamped to the strip).
  if n <= 0 or w <= 0: return 0
  let col = clamp(int((x - x0) / w * float32(n)), 0, n - 1)
  n - 1 - col

proc edgeX*(range: TimeRange, x0, w: float32, n: int): tuple[left, right: float32] =
  ## Where the older / the newer end of the range sits (column borders).
  let colW = w / float32(max(1, n))
  (x0 + float32(n - 1 - range.ageMax) * colW, x0 + float32(n - range.ageMin) * colW)

proc grabMode*(x, x0, w: float32, n: int, range: TimeRange): DragMode =
  ## What a press at x does: grab an end, move the range, or draw a new one. A full range cannot be moved.
  let edges = edgeX(range, x0, w, n)
  if abs(x - edges.left) <= HandleZone and abs(x - edges.left) <= abs(x - edges.right): return dmLeft
  if abs(x - edges.right) <= HandleZone: return dmRight
  if x > edges.left and x < edges.right and not range.isFull(n): return dmMove
  dmNew

proc dragRange*(mode: DragMode, anchor, ageNow: int, startRange: TimeRange, n: int): TimeRange =
  ## The range while the mouse is dragged: `anchor` is the age under the press, `ageNow` the one under the mouse, `r0` the
  ## range at the press. Always inside 0 .. n-1 and at least one day.
  let high = max(0, n - 1)
  case mode
  of dmNew: result = TimeRange(ageMin: min(anchor, ageNow), ageMax: max(anchor, ageNow))
  of dmLeft: result = TimeRange(ageMin: startRange.ageMin, ageMax: max(ageNow, startRange.ageMin))
  of dmRight: result = TimeRange(ageMin: min(ageNow, startRange.ageMax), ageMax: startRange.ageMax)
  of dmMove:
    let width = startRange.ageMax - startRange.ageMin
    let low = clamp(startRange.ageMin + (ageNow - anchor), 0, max(0, high - width))
    result = TimeRange(ageMin: low, ageMax: low + width)
  result = clampRange(result, n)

proc dayLabel*(age: int, now: int64): string =
  fromUnix(now - int64(age) * 86400).local.format("MMM d")

proc rangeLabel*(range: TimeRange, n: int, now: int64): string =
  if range.isFull(n): "all"
  elif range.ageMin == 0 and range.ageMax == 0: "last 24 h"
  elif range.ageMin == range.ageMax: dayLabel(range.ageMin, now)
  else: &"{dayLabel(range.ageMax, now)} – {(if range.ageMin == 0: \"now\" else: dayLabel(range.ageMin, now))}"
