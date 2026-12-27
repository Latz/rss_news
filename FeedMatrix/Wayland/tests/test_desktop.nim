## The desktop integration without a desktop: accent colour -> palette, the portal's SettingChanged, the taskbar
## properties, the single-instance hand-over and the KWin script pieces. No session bus needed.
##
## Input:  made-up accent colours, portal and D-Bus values; a throw-away folder.
## Output: the test results.
import std/[os, options, strutils]
import unittest2
import dbus, desktop, kwinbridge
import ../src/feedmatrix/autotheme
import ../src/winsys
from ../../common/src/feedmatrix/prefs/theme import Palettes

proc accent(r, g, b: float): Accent =
  ## A known accent colour.
  ## Input:  r, g, b: its channels, 0 to 1
  ## Output: the colour as the portal gives it
  Accent(known: true, r: r, g: g, b: b)

setAppId("de.latz.feedmatrix")

suite "theme auto":
  test "accent colours map to the nearest FeedMatrix accent":
    check accentName(accent(0.24, 0.68, 0.91)) == "blue"     # Breeze blue
    check accentName(accent(0.0, 0.737, 0.831)) == "teal"    # this desktop's cyan
    check accentName(accent(0.58, 0.40, 0.92)) == "violet"
    check accentName(accent(0.24, 0.70, 0.35)) == "grass"
    check accentName(accent(0.96, 0.66, 0.08)) == "amber"
  test "no accent or a grey one: blue":
    check accentName(Accent()) == "blue"
    check accentName(accent(0.5, 0.5, 0.52)) == "blue"
  test "colour scheme: portal first, Qt's guess without a preference":
    check themeFor(Appearance(dark: 1), qtDark = false) == "blue-dark"
    check themeFor(Appearance(dark: 2), qtDark = true) == "blue-light"
    check themeFor(Appearance(dark: 0), qtDark = true) == "blue-dark"
    check themeFor(Appearance(dark: 0, accent: accent(0.96, 0.66, 0.08)), qtDark = false) == "amber-light"
  test "every name themeFor can give is a palette":
    var names: seq[string]
    for (name, _) in Palettes: names.add name
    for dark in 0 .. 2:
      for colour in [Accent(), accent(0.24, 0.68, 0.91), accent(0.0, 0.74, 0.83), accent(0.58, 0.4, 0.92),
                     accent(0.24, 0.7, 0.35), accent(0.96, 0.66, 0.08), accent(0.9, 0.1, 0.1), accent(0.9, 0.2, 0.6)]:
        for qtDark in [false, true]:
          check themeFor(Appearance(dark: dark, accent: colour), qtDark) in names
  test "SettingChanged updates light / dark and the accent":
    var look = Appearance(dark: 2)
    check look.appearanceChanged(Incoming(signal: true, member: "SettingChanged",
                                          strings: @["org.freedesktop.appearance", "color-scheme"], numbers: @[1.0]))
    check look.dark == 1
    check look.appearanceChanged(Incoming(signal: true, member: "SettingChanged",
                                          strings: @["org.freedesktop.appearance", "accent-color"], numbers: @[0.1, 0.2, 0.9]))
    check look.accent.known and accentName(look.accent) == "blue"
    check not look.appearanceChanged(Incoming(signal: true, member: "SettingChanged",
                                              strings: @["org.freedesktop.appearance", "color-scheme"], numbers: @[1.0]))
    check not look.appearanceChanged(Incoming(signal: true, member: "SettingChanged",
                                              strings: @["org.kde.kdeglobals.General", "ColorScheme"], numbers: @[2.0]))
  test "an accent outside 0..1 (portal: none set) is no accent":
    var look = Appearance()
    discard look.appearanceChanged(Incoming(signal: true, member: "SettingChanged",
                                            strings: @["org.freedesktop.appearance", "accent-color"], numbers: @[-1.0, -1.0, -1.0]))
    check not look.accent.known

suite "taskbar":
  test "badge and bar properties":
    let props = launcherProps(24, 0.5)
    check props[0][0] == "count" and props[0][1].x == 24
    check props[1][0] == "count-visible" and props[1][1].b
    check props[2][0] == "progress" and props[2][1].d == 0.5
    check props[3][0] == "progress-visible" and props[3][1].b
  test "nothing to show":
    let props = launcherProps(0, -1)
    check not props[1][1].b and not props[3][1].b
    check props[2][1].d == 0.0
  test "the app uri names the desktop file":
    check appUri() == "application://de.latz.feedmatrix.desktop"

suite "one instance":
  test "the token travels first, OPML paths become absolute":
    let args = activationArgs("tok", @["--import-opml", "feeds.opml"])
    check args[0] == "tok"
    check args[1] == "--import-opml"
    check args[2] == getCurrentDir() / "feeds.opml"
    let opened = activationArgs("", @["sub/a.OPML"])
    check opened == @["", getCurrentDir() / "sub/a.OPML"]
  test "parseActivation is the inverse":
    let activation = parseActivation(@["tok", "--import-opml", "/x/f.opml"])
    check activation.token == "tok"
    check opmlFiles(activation.args) == @["/x/f.opml"]
    check parseActivation(@[]).args.len == 0
  test "OPML files on a command line":
    check opmlFiles(@["--import-opml", "a.xml", "b.opml", "c.txt"]) == @["a.xml", "b.opml"]
    check opmlFiles(@["--import-opml"]) == newSeq[string]()

suite "KWin bridge":
  test "geometry answers":
    check parseGeometry("10:-20:1200:700") == some(WindowGeometry(x: 10, y: -20, width: 1200, height: 700))
    check parseGeometry("10:20:1200").isNone
    check parseGeometry("a:b:c:d").isNone
  test "scripts find our window by app id and process":
    let js = forOurWindow(placeJs(5, 6))
    check "w.resourceClass == \"de.latz.feedmatrix\"" in js
    check "w.pid == " & $getCurrentProcessId() in js
    check "x: 5, y: 6" in js
    let report = forOurWindow(reportJs())
    check "callDBus(\"de.latz.feedmatrix\", \"/de/latz/feedmatrix\", \"de.latz.feedmatrix\", \"Geometry\"" in report

suite "autostart":
  test "XDG autostart entry on and off":
    let config = getTempDir() / ("feedmatrix_autostart_" & $getCurrentProcessId())
    removeDir(config)
    let old = getEnv("XDG_CONFIG_HOME")
    putEnv("XDG_CONFIG_HOME", config)
    defer:
      putEnv("XDG_CONFIG_HOME", old)
      removeDir(config)
    let path = config / "autostart" / "de.latz.feedmatrix.desktop"
    check autostartFile("feedmatrix") == path
    check not isAutostart("feedmatrix")
    setAutostart("feedmatrix", true)
    check isAutostart("feedmatrix")
    check ("Exec=" & getAppFilename() & " --autostart") in readFile(path)
    writeFile(path, readFile(path) & "Hidden=true\n")   # switched off by the desktop's autostart settings
    check not isAutostart("feedmatrix")
    setAutostart("feedmatrix", false)
    check not fileExists(path)
    check not isAutostart("feedmatrix")
