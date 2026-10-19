import std/strutils
import unittest2
import entitymesh/timeline

let now = 1_800_000_000'i64

suite "timeline":
  test "ages are whole days back from now; the future is today":
    check ageOf(now - 100, now) == 0
    check ageOf(now - 86399, now) == 0
    check ageOf(now - 86400, now) == 1
    check ageOf(now + 5000, now) == 0
    let r = TimeRange(ageMin: 1, ageMax: 2)
    check not inRange(now - 3600, now, r)
    check inRange(now - 86400 - 5, now, r)
    check inRange(now - 3 * 86400 + 1, now, r)
    check not inRange(now - 3 * 86400, now, r)

  test "presets fit the number of days":
    check presetRange(0, 30) == TimeRange(ageMin: 0, ageMax: 0)
    check presetRange(1, 30) == TimeRange(ageMin: 0, ageMax: 6)
    check presetRange(2, 14) == TimeRange(ageMin: 0, ageMax: 13)
    check presetRange(3, 30).isFull(30)
    check not presetRange(1, 30).isFull(30)

  test "the column under the mouse; the oldest day is on the left":
    check dayAt(100, 100, 300, 30) == 29
    check dayAt(399, 100, 300, 30) == 0
    check dayAt(10, 100, 300, 30) == 29           # outside: clamped
    check dayAt(900, 100, 300, 30) == 0

  test "grabbing: ends, inside, outside; a full range cannot be moved":
    let r = TimeRange(ageMin: 2, ageMax: 9)         # 30 columns of 10 px from x = 100
    let e = edgeX(r, 100, 300, 30)
    check e.left == 100 + 20 * 10'f32 and e.right == 100 + 28 * 10'f32
    check grabMode(e.left + 3, 100, 300, 30, r) == dmLeft
    check grabMode(e.right - 4, 100, 300, 30, r) == dmRight
    check grabMode((e.left + e.right) / 2, 100, 300, 30, r) == dmMove
    check grabMode(120, 100, 300, 30, r) == dmNew
    check grabMode(200, 100, 300, 30, fullRange(30)) == dmNew
    check grabMode(100, 100, 300, 30, fullRange(30)) == dmLeft

  test "dragging keeps the range inside the strip and at least one day":
    let r0 = TimeRange(ageMin: 3, ageMax: 8)
    check dragRange(dmNew, 10, 4, r0, 30) == TimeRange(ageMin: 4, ageMax: 10)
    check dragRange(dmLeft, 8, 20, r0, 30) == TimeRange(ageMin: 3, ageMax: 20)
    check dragRange(dmLeft, 8, 0, r0, 30) == TimeRange(ageMin: 3, ageMax: 3)       # not past the other end
    check dragRange(dmRight, 3, 12, r0, 30) == TimeRange(ageMin: 8, ageMax: 8)
    check dragRange(dmRight, 3, 0, r0, 30) == TimeRange(ageMin: 0, ageMax: 8)
    check dragRange(dmMove, 5, 9, r0, 30) == TimeRange(ageMin: 7, ageMax: 12)      # four days older
    check dragRange(dmMove, 5, -40, r0, 30) == TimeRange(ageMin: 0, ageMax: 5)     # stops at today
    check dragRange(dmMove, 5, 99, r0, 30) == TimeRange(ageMin: 24, ageMax: 29)    # stops at the oldest day

  test "labels":
    check rangeLabel(fullRange(30), 30, now) == "all"
    check rangeLabel(TimeRange(ageMin: 0, ageMax: 0), 30, now) == "last 24 h"
    check rangeLabel(TimeRange(ageMin: 0, ageMax: 6), 30, now).endsWith("now")
