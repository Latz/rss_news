import unittest2
import newsgist/controls

suite "controls":
  test "track ends and middle":
    check ratioAt(100, 100, 500) == 1.0
    check ratioAt(500, 100, 500) == 0.1
    check ratioAt(300, 100, 500) == 0.55
    check ratioAt(-50, 100, 500) == 1.0
    check ratioAt(900, 100, 500) == 0.1
    check ratioAt(5, 10, 10) == 1.0

  test "thumb and ratio are inverse":
    for percent in 10 .. 100:
      let ratio = percent / 100
      check abs(ratioAt(thumbX(ratio, 20, 420), 20, 420) - ratio) < 0.0051

  test "keys":
    check ratioForKey(1.0, nkRight) == 0.95
    check ratioForKey(0.1, nkRight) == 0.1
    check ratioForKey(0.5, nkLeft) == 0.55
    check ratioForKey(0.5, nkPgDn) == 0.3
    check ratioForKey(0.9, nkPgUp) == 1.0
    check ratioForKey(0.5, nkHome) == 1.0
    check ratioForKey(0.5, nkEnd) == 0.1
    check ratioForKey(0.5, nkUp) == 0.5

  test "wheel":
    check ratioForWheel(0.5, 1) == 0.55
    check ratioForWheel(0.5, -2) == 0.4
    check ratioForWheel(1.0, 3) == 1.0

  test "selection":
    check moveSelection(0, 5, nkUp) == 0
    check moveSelection(4, 5, nkDown) == 4
    check moveSelection(2, 5, nkDown) == 3
    check moveSelection(3, 0, nkDown) == 0
    check percent(0.35) == 35
