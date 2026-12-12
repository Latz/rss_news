## The Wayland parts without a desktop: the desktop's accent colour in the automatic palette, the KWin scripts for
## newsboard's app id, the portal helpers; with Qt (offscreen): picture decoding and text measuring of the canvas.
## Run with QT_QPA_PLATFORM=offscreen.
import std/[os, strutils]
import nimqt
import nimqt/qapplication
import unittest2
import dbus, desktop, kwinbridge
import platform
import ui/[themecolors, boardtypes]
import newsboard/ui/canvas_qt

nimqt.init
let application {.used.} = newQApplication(@[])
initFonts()

proc accentBlue(): int {.nimcall, gcsafe.} = 0x00BCD4
proc noAccent(): int {.nimcall, gcsafe.} = -1
proc dark(): bool {.nimcall, gcsafe.} = true

suite "palette":
  test "automatic: the desktop's accent colour":
    darkHook = dark
    accentHook = accentBlue
    gThemeMode = tmAuto
    let palette = resolvePalette()
    check palette.dark
    check palette.accent == 0x00BCD4
  test "a fixed scheme keeps its own accent":
    gThemeMode = tmDark
    check resolvePalette().accent == 0x5B9BFF
    gThemeMode = tmLight
    check resolvePalette().accent == 0x2F6FDE
  test "no accent known: the palette's own":
    gThemeMode = tmAuto
    accentHook = noAccent
    check resolvePalette().accent == 0x5B9BFF
    accentHook = nil
    check systemAccent() == -1

suite "desktop":
  test "portal colour scheme and accent":
    check Appearance(dark: 1).prefersDark(false)
    check not Appearance(dark: 2).prefersDark(true)
    check Appearance(dark: 0).prefersDark(true)
    check Accent(known: true, r: 0.0, g: 0.737, b: 0.831).accentRgb == 0x00BCD4
    check Accent().accentRgb == -1
  test "KWin scripts for newsboard":
    setAppId("de.latz.newsboard")
    check objectPath == "/de/latz/newsboard"
    check placementPlugin() == "newsboard-placement"
    check watcherPlugin() == "newsboard-geometry"
    check appUri() == "application://de.latz.newsboard.desktop"
    check ours() == "w.resourceClass == \"de.latz.newsboard\" && w.pid == " & $getCurrentProcessId()
    let report = forOurWindow(reportJs())
    check "callDBus(\"de.latz.newsboard\", \"/de/latz/newsboard\", \"de.latz.newsboard\", \"Geometry\"" in report

suite "canvas":
  let icon = currentSourcePath().parentDir.parentDir.parentDir / "Linux" / "de.latz.newsboard.svg"
  let png = currentSourcePath().parentDir.parentDir.parentDir.parentDir / "FeedMatrix" / "Wayland" / "de.latz.feedmatrix.png"
  test "a picture covers the box, aspect kept":
    let image = decodeImageFile(png, 200, 100)   # square source: 200 wide, cropped to 100 by the caller
    check image.width == 200 and image.height == 200
    check image.pixels.len == 200 * 200 * 4
  test "premultiplied BGRA":
    let image = decodeImageFile(png, 40, 40)
    var ok = true
    for i in countup(0, image.pixels.len - 4, 4):
      for c in 0 .. 2:
        if image.pixels[i + c] > image.pixels[i + 3]: ok = false
    check ok
  test "an SVG through Qt's plugin, a missing file":
    discard decodeImageFile(icon, 64, 64)   # with or without Qt's SVG plugin: no crash
    check decodeImageFile("/nonexistent.png", 10, 10).width == 0
  test "text: one line vs. wrapped":
    var canvas: QtCanvas
    let text = "Klimakonferenz einigt sich auf Abschlusserklärung nach langen Verhandlungen"
    let width = canvas.measureRaw(frRow, text)
    check width > 200
    check canvas.measureRaw(frRow, "kurz") < width
    let oneLine = canvas.textHeightRaw(frBody, "kurz", 400)
    let wrapped = canvas.textHeightRaw(frBody, text, 150)
    check oneLine > 10
    check wrapped >= oneLine * 3                   # wraps into several lines at 150 px
    check canvas.textHeightRaw(frTitle, text, 300) > canvas.textHeightRaw(frBody, text, 300)   # larger font
