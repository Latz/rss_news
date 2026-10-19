## The time range of the headlines (the timeline strip): pure logic, no UI. Ages are whole days back from now (0 = the
## last 24 h), the range holds both ends; the strip has `n` day columns, the oldest on the left, today on the right.
import std/[times, strformat]

type
  TimeRange* = object
    ageMin*, ageMax*: int      ## the newer / the older end, in days (0 <= ageMin <= ageMax < n)
  DragMode* = enum dmNew, dmLeft, dmRight, dmMove

const HandleZone* = 7'f32      ## px either side of an end of the range that grab it

proc fullRange*(n: int): TimeRange = TimeRange(ageMin: 0, ageMax: max(0, n - 1))

proc isFull*(r: TimeRange, n: int): bool = r.ageMin <= 0 and r.ageMax >= n - 1

proc ageOf*(ts, now: int64): int =
  ## Whole days between `ts` and `now` (the same bucketing as the SQL of store.articlesPerDay); the future counts as today.
  if now > ts: int((now - ts) div 86400) else: 0

proc inRange*(ts, now: int64, r: TimeRange): bool =
  let a = ageOf(ts, now)
  a >= r.ageMin and a <= r.ageMax

proc presetRange*(idx, n: int): TimeRange =
  ## 0: the last 24 h, 1: 7 days, 2: 30 days, else everything.
  case idx
  of 0: TimeRange(ageMin: 0, ageMax: 0)
  of 1: TimeRange(ageMin: 0, ageMax: min(6, n - 1))
  of 2: TimeRange(ageMin: 0, ageMax: min(29, n - 1))
  else: fullRange(n)

proc clampRange*(r: TimeRange, n: int): TimeRange =
  let hi = max(0, n - 1)
  result.ageMin = clamp(r.ageMin, 0, hi)
  result.ageMax = clamp(max(r.ageMax, result.ageMin), 0, hi)

proc dayAt*(x, x0, w: float32, n: int): int =
  ## The age (days) of the column under x (clamped to the strip).
  if n <= 0 or w <= 0: return 0
  let col = clamp(int((x - x0) / w * float32(n)), 0, n - 1)
  n - 1 - col

proc edgeX*(r: TimeRange, x0, w: float32, n: int): tuple[left, right: float32] =
  ## Where the older / the newer end of the range sits (column borders).
  let colW = w / float32(max(1, n))
  (x0 + float32(n - 1 - r.ageMax) * colW, x0 + float32(n - r.ageMin) * colW)

proc grabMode*(x, x0, w: float32, n: int, r: TimeRange): DragMode =
  ## What a press at x does: grab an end, move the range, or draw a new one. A full range cannot be moved.
  let e = edgeX(r, x0, w, n)
  if abs(x - e.left) <= HandleZone and abs(x - e.left) <= abs(x - e.right): return dmLeft
  if abs(x - e.right) <= HandleZone: return dmRight
  if x > e.left and x < e.right and not r.isFull(n): return dmMove
  dmNew

proc dragRange*(mode: DragMode, anchor, ageNow: int, r0: TimeRange, n: int): TimeRange =
  ## The range while the mouse is dragged: `anchor` is the age under the press, `ageNow` the one under the mouse, `r0` the
  ## range at the press. Always inside 0 .. n-1 and at least one day.
  let hi = max(0, n - 1)
  case mode
  of dmNew: result = TimeRange(ageMin: min(anchor, ageNow), ageMax: max(anchor, ageNow))
  of dmLeft: result = TimeRange(ageMin: r0.ageMin, ageMax: max(ageNow, r0.ageMin))
  of dmRight: result = TimeRange(ageMin: min(ageNow, r0.ageMax), ageMax: r0.ageMax)
  of dmMove:
    let width = r0.ageMax - r0.ageMin
    let lo = clamp(r0.ageMin + (ageNow - anchor), 0, max(0, hi - width))
    result = TimeRange(ageMin: lo, ageMax: lo + width)
  result = clampRange(result, n)

proc dayLabel*(age: int, now: int64): string =
  fromUnix(now - int64(age) * 86400).local.format("MMM d")

proc rangeLabel*(r: TimeRange, n: int, now: int64): string =
  if r.isFull(n): "all"
  elif r.ageMin == 0 and r.ageMax == 0: "last 24 h"
  elif r.ageMin == r.ageMax: dayLabel(r.ageMin, now)
  else: &"{dayLabel(r.ageMax, now)} – {(if r.ageMin == 0: \"now\" else: dayLabel(r.ageMin, now))}"
