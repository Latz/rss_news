## The Wayland parts of GlanceNews without a desktop: the tall window and the flip decision with KWin's work area,
## the KWin answers with the work area, the scripts of the tool window. No session bus needed.
import std/[options, strutils]
import unittest2
import desktop, kwinbridge
import layout, theme

const
  TallH = 2 * H1 - H0
  Rise = H1 - H0

suite "tall window":
  test "the header slot sits Rise below the window top":
    check tallWindow(500, 1) == (500 - Rise, TallH)
    check baseFromTall(500 - Rise, 1) == 500
  test "collapsed and expanded downwards: the content starts at the header slot":
    check contentTop(false, H0.float) == Rise.float
    check contentTop(false, H1.float) == Rise.float
  test "flipped: the content grows upwards, the header stays":
    check contentTop(true, H1.float) == 0.0
    check contentTop(true, H0.float) == Rise.float
    check headerOffset(true, H1.float) + contentTop(true, H1.float) == Rise.float

suite "flip with KWin's work area":
  # this desktop: a 54 px panel on the left, 1866 x 1080 work area
  let area = parseGeometry("1516:-68:380:250:54:0:1866:1080").get
  test "the answer carries the work area":
    check area.areaKnown
    check (area.areaX, area.areaY, area.areaWidth, area.areaHeight) == (54, 0, 1866, 1080)
    check baseFromTall(area.y, 1) == 24
  test "near the top: expands downwards":
    check not flipsUp(24, H1, H0, area.areaY, area.areaY + area.areaHeight)
  test "near the bottom: expands upwards":
    check flipsUp(1000, H1, H0, area.areaY, area.areaY + area.areaHeight)
  test "an answer without the work area (FeedMatrix, newsboard) stays valid":
    let plain = parseGeometry("10:20:300:200").get
    check not plain.areaKnown and plain.x == 10

suite "KWin scripts":
  setAppId("de.latz.glancenews")
  test "the report asks for the work area":
    let js = reportJs(withArea = true)
    check "workspace.clientArea(KWin.MaximizeArea, w)" in js
    check "\"Geometry\"" in js
    check "clientArea" notin reportJs()
  test "names":
    check objectPath == "/de/latz/glancenews"
    check placementPlugin() == "glancenews-placement"
    check appUri() == "application://de.latz.glancenews.desktop"

suite "theme":
  test "portal light / dark":
    check paletteFor(Appearance(dark: 1).prefersDark(false)).dark
    check not paletteFor(Appearance(dark: 2).prefersDark(true)).dark
    check paletteFor(Appearance(dark: 0).prefersDark(true)).dark
