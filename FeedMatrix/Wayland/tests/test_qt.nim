## The Qt parts that need no window system: cell metrics and font fallback (gfx.nim), picture decoding (pixels.nim).
## Run with QT_QPA_PLATFORM=offscreen.
##
## Input:  font names, made-up pictures, numbers of seconds.
## Output: the test results.
import std/os
import nimqt
import nimqt/qapplication
import unittest2
import ../src/feedmatrix/gfx
import ../src/reader2/pixels
from ../src/reader2/settingsdlg import intervalText

nimqt.init
let application {.used.} = newQApplication(@[])

suite "gfx":
  test "cell metrics of a monospace font":
    gfxFont("Monospace", 14)
    check cw > 4 and cw < 14
    check rh >= 14
    check tOff >= 0 and tOff < rh / 2
  test "an unknown font falls back to an installed one":
    gfxFont("No Such Font 12345", 14)
    check gfxName() != "No Such Font 12345"
    check cw > 0
  test "larger size, larger cells":
    gfxFont("Monospace", 12)
    let small = (cw, rh)
    gfxFont("Monospace", 24)
    check cw > small[0] and rh > small[1]

suite "pictures":
  let icon = readFile(currentSourcePath().parentDir.parentDir / "de.latz.feedmatrix.png")
  test "decoded and scaled down to the width asked for":
    let pixels = decodeImage(icon, 100)
    check pixels.width == 100 and pixels.height == 100
    check pixels.data.len == 100 * 100 * 4
  test "kept at its size when smaller":
    let pixels = decodeImage(icon, 1000)
    check pixels.width == 256
  test "premultiplied BGRA: no channel above alpha":
    let pixels = decodeImage(icon, 64)
    var ok = true
    for i in countup(0, pixels.data.len - 4, 4):
      let alpha = pixels.data[i + 3].ord
      for c in 0 .. 2:
        if pixels.data[i + c].ord > alpha: ok = false
    check ok
  test "the same picture in two sizes has a similar hash":
    let a = decodeImage(icon, 64).hash
    let b = decodeImage(icon, 200).hash
    var differing = 0
    for bit in 0 ..< 64:
      if ((a shr bit) and 1) != ((b shr bit) and 1): inc differing
    check differing <= 6
  test "not a picture":
    check decodeImage("<html>no</html>", 100).data.len == 0
    check decodeImage("", 100).data.len == 0

suite "settings window":
  test "check intervals read like on Windows":
    check intervalText(0) == ""
    check intervalText(900) == "15 min"
    check intervalText(3 * 3600) == "3 h"
    check intervalText(86400) == "1 d"
