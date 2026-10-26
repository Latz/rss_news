## The settings, advanced, feed-manager and debug windows driven through real
## window messages: values must round-trip through the controls, buttons must do
## what they say, and Cancel must discard. Modal dialogs are scripted by a helper
## thread (robot.nim).

import std/[os, tables, strutils, sequtils, times]
import unittest2
import winim/lean
import midashigawa/[config, theme, model, opml]
import midashigawa/dialogs/wincontrols
import midashigawa/dialogs/settingsdialog as sd
import midashigawa/dialogs/advanceddialog as ad
import midashigawa/dialogs/feedmanager as fm
import midashigawa/dialogs/debugdialog as dd
import robot
import testserver

proc watchdog() {.thread.} =
  sleep(200_000)
  echo "TEST TIMEOUT: a modal dialog never closed"
  quit(3)

var gWatchdog: Thread[void]
createThread(gWatchdog, watchdog)

proc owner(): HWND =
  CreateWindowExW(DWORD(0), "STATIC", "owner", DWORD(WS_POPUP), -32000, -32000, 100, 100,
                  0, 0, GetModuleHandleW(nil), nil)

proc pump(waitMilliseconds: int) =
  let until = GetTickCount() + DWORD(waitMilliseconds)
  var msg: MSG
  while GetTickCount() < until:
    while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
      TranslateMessage(addr msg); discard DispatchMessageW(addr msg)
    sleep(5)

proc win(cls: string): HWND = FindWindowW(newWideCString(cls), nil)

proc sample(): Config =
  result = defaultConfig()
  result.feeds = @[newFeed("https://a.example/rss", "Alpha"), newFeed("https://b.example/rss")]
  result.feeds[1].enabled = false
  result.refreshIntervalMinutes = 30
  result.scrollSpeedPxPerSec = 120
  result.maxItemsPerFeed = 25
  result.feedTimeoutSec = 20
  result.oldAfterDays = 2
  result.oldAfterHours = 6
  result.removeOldItems = true
  result.fontFamily = "Consolas"
  result.fontPointSize = 14
  result.tickerWidth = 700
  result.windowOpacity = 0.75
  result.timestampMode = tmPublish
  result.alwaysOnTop = false
  result.themeKind = tkCyberpunk
  result.customBg = 0x0D0B18; result.customText = 0x00F3FF; result.customAccent = 0xFF0055
  result.userAgent = "Sample/2.0"
  result.proxyServer = "proxy.example:8080"
  result.parallelRequests = 6
  result.maxFps = 30
  result.pauseOnHover = false
  result.pauseOnFullscreen = true
  result.windowX = 123; result.windowY = 456; result.screenName = "\\\\.\\DISPLAY9"

# ── settings dialog (modeless: driven with SendMessage from the test thread) ──

var saved, previews: seq[Config]
var gPicked: string

proc openSettings(cfg: Config): HWND =
  saved.setLen(0); previews.setLen(0)
  showSettingsDialog(0, cfg, proc(config: Config) = saved.add(config), proc(config: Config) = previews.add(config))
  pump(50)
  result = win(sd.DLG_CLASS)

proc edit(h: HWND, id: int, text: string) =
  discard SetWindowTextW(GetDlgItem(h, int32(id)), newWideCString(text))

suite "settings dialog":
  test "OK returns exactly the configuration it was opened with":
    let cfg = sample()
    let h = openSettings(cfg)
    check h != 0
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check saved.len == 1
    check saved[0] == cfg
    check win(sd.DLG_CLASS) == 0                      # closed

  test "edited fields end up in the saved configuration, invalid ones are clamped":
    let h = openSettings(sample())
    edit(h, sd.IDC_REFRESH, "0")
    edit(h, sd.IDC_SPEED, "77")
    edit(h, sd.IDC_MAXITEMS, "abc")
    edit(h, sd.IDC_OLDDAYS, "-5")
    edit(h, sd.IDC_OLDHOURS, "12")
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    let config = saved[0]
    check config.refreshIntervalMinutes == 1
    check config.scrollSpeedPxPerSec == 77
    check config.maxItemsPerFeed == 1
    check config.oldAfterDays == 0 and config.oldAfterHours == 12

  test "Cancel and closing the window hand back the original configuration":
    let cfg = sample()
    var h = openSettings(cfg)
    edit(h, sd.IDC_SPEED, "999")
    discard SendMessageW(h, WM_COMMAND, IDCANCEL, 0)
    check saved == @[cfg]
    h = openSettings(cfg)
    discard SendMessageW(h, WM_CLOSE, 0, 0)
    check saved == @[cfg]

  test "Apply saves and keeps the window; a later Cancel restores the applied state":
    let cfg = sample()
    let h = openSettings(cfg)
    edit(h, sd.IDC_SPEED, "55")
    discard SendMessageW(h, WM_COMMAND, sd.IDC_APPLY, 0)
    check saved.len == 1 and saved[0].scrollSpeedPxPerSec == 55
    check win(sd.DLG_CLASS) == h
    edit(h, sd.IDC_SPEED, "66")
    discard SendMessageW(h, WM_COMMAND, IDCANCEL, 0)
    check saved.len == 2 and saved[1].scrollSpeedPxPerSec == 55

  test "the opacity slider previews live":
    let h = openSettings(sample())
    let slider = GetDlgItem(h, sd.IDC_OPACITY)
    discard SendMessageW(slider, 0x0405, 1, 40)               # TBM_SETPOS
    discard SendMessageW(h, WM_HSCROLL, 0, cast[LPARAM](slider))
    check previews.len == 1 and previews[0].windowOpacity == 0.4
    discard SendMessageW(h, WM_COMMAND, IDCANCEL, 0)

  test "picking a theme previews it and copies the preset colours into the custom fields":
    let h = openSettings(defaultConfig())
    let combo = GetDlgItem(h, sd.IDC_THEME)
    discard SendMessageW(combo, CB_SETCURSEL, WPARAM(ord(tkCyberpunk)), 0)
    discard SendMessageW(h, WM_COMMAND, MAKEWPARAM(sd.IDC_THEME, CBN_SELCHANGE), cast[LPARAM](combo))
    check previews.len == 1
    check previews[0].themeKind == tkCyberpunk and previews[0].customBg == 0x0D0B18
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check saved[0].themeKind == tkCyberpunk and saved[0].customAccent == 0xFF0055

  test "clicking the switches flips them":
    let h = openSettings(defaultConfig())               # alwaysOnTop true, removeOldItems false
    for id in [sd.IDC_ONTOP, sd.IDC_REMOVEOLD]:
      discard SendMessageW(h, WM_COMMAND, MAKEWPARAM(id, BN_CLICKED), cast[LPARAM](GetDlgItem(h, int32(id))))
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check not saved[0].alwaysOnTop and saved[0].removeOldItems

  test "the timestamp dropdown selects the mode":
    let h = openSettings(defaultConfig())
    let combo = GetDlgItem(h, sd.IDC_TIMESTAMP)
    discard SendMessageW(combo, CB_SETCURSEL, WPARAM(ord(tmNone)), 0)
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check saved[0].timestampMode == tmNone

  test "opening it twice only shows one window":
    let h = openSettings(defaultConfig())
    showSettingsDialog(0, defaultConfig(), proc(config: Config) = saved.add(config))
    check win(sd.DLG_CLASS) == h
    discard SendMessageW(h, WM_COMMAND, IDCANCEL, 0)

  test "Advanced... opens the advanced dialog and its result flows into the saved config":
    let h = openSettings(sample())
    startRobot(@[step(ad.DLG_CLASS, opSetText, ad.IDC_UA, "Robot/3.0"),
                 step(ad.DLG_CLASS, opSetText, ad.IDC_FPS, "60"),
                 step(ad.DLG_CLASS, opCommand, IDOK)])
    discard SendMessageW(h, WM_COMMAND, sd.IDC_ADVANCED, 0)      # modal: returns when the robot pressed OK
    finishRobot()
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check saved[0].userAgent == "Robot/3.0" and saved[0].maxFps == 60
    check saved[0].themeKind == tkCyberpunk                      # untouched settings survive

  test "Manage Feeds... opens the feed manager and its reordering is saved":
    let h = openSettings(sample())
    startRobot(@[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 0),
                 step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),
                 step(fm.FM_CLASS, opCommand, IDOK)])
    discard SendMessageW(h, WM_COMMAND, sd.IDC_FEEDMGR, 0)
    finishRobot()
    discard SendMessageW(h, WM_COMMAND, IDOK, 0)
    check allUrls(saved[0].feeds) == @["https://b.example/rss", "https://a.example/rss"]

# ── advanced dialog (modal) ──

proc runAdvanced(cfg: var Config, steps: seq[Step]): bool =
  let ownerWindow = owner()
  startRobot(steps)
  result = showAdvancedSettingsDialog(ownerWindow, cfg)
  finishRobot()
  discard DestroyWindow(ownerWindow)

suite "advanced dialog":
  test "OK without changes keeps every value (autostart mirrors the registry)":
    var cfg = sample()
    let before = cfg
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opCommand, IDOK)])
    var expected = before
    expected.autostart = cfg.autostart
    check cfg == expected

  test "Cancel and closing leave the configuration alone":
    var cfg = sample()
    let before = cfg
    check not runAdvanced(cfg, @[step(ad.DLG_CLASS, opSetText, ad.IDC_UA, "Changed"),
                                 step(ad.DLG_CLASS, opCommand, IDCANCEL)])
    check cfg == before
    check not runAdvanced(cfg, @[step(ad.DLG_CLASS, opClose)])
    check cfg == before

  test "network and performance fields are read back and clamped":
    var cfg = sample()
    check runAdvanced(cfg, @[
      step(ad.DLG_CLASS, opSetText, ad.IDC_UA, "  My Agent  "),
      step(ad.DLG_CLASS, opSetText, ad.IDC_PROXY, "px:3128"),
      step(ad.DLG_CLASS, opSetText, ad.IDC_PARALLEL, "99"),
      step(ad.DLG_CLASS, opSetText, ad.IDC_TIMEOUT, "0"),
      step(ad.DLG_CLASS, opSetText, ad.IDC_FPS, "5"),
      step(ad.DLG_CLASS, opCommand, IDOK)])
    check cfg.userAgent == "My Agent" and cfg.proxyServer == "px:3128"
    check cfg.parallelRequests == 16 and cfg.feedTimeoutSec == 1
    check cfg.maxFps == 10
    var cfg2 = sample()
    check runAdvanced(cfg2, @[step(ad.DLG_CLASS, opSetText, ad.IDC_FPS, "0"),
                              step(ad.DLG_CLASS, opSetText, ad.IDC_FPS, "1000"),
                              step(ad.DLG_CLASS, opCommand, IDOK)])
    check cfg2.maxFps == 240

  test "switches toggle and are saved":
    var cfg = sample()                                   # hover off, fullscreen on
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_HOVER),
                             step(ad.DLG_CLASS, opClick, ad.IDC_FULLSCR),
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    check cfg.pauseOnHover and not cfg.pauseOnFullscreen

  test "cancelling the colour picker keeps theme and colours":
    var cfg = sample()
    let before = cfg
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_BGBTN),
                             step("#32770", opCommand, IDCANCEL),           # the colour dialog
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    check cfg.themeKind == before.themeKind and cfg.customBg == before.customBg

  test "the colour picker OK without a change keeps the theme too":
    var cfg = sample()
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_TEXTBTN),
                             step("#32770", opCommand, IDOK),
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    check cfg.themeKind == tkCyberpunk and cfg.customText == 0x00F3FF

  test "Export writes a config file, Import reads it back and keeps the window geometry":
    let path = getTempDir() / "midashigawa_dialog_export.json"
    removeFile(path)
    gPicked = path
    ad.pickFile = proc(save: bool): string = gPicked
    var cfg = sample()
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_EXPORT),
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    check fileExists(path) and isConfigFile(path)
    check loadConfig(path).userAgent == "Sample/2.0"
    # import into a different config: everything but position/size comes from the file
    var other = defaultConfig()
    other.windowX = 7; other.windowY = 8; other.tickerWidth = 321
    check runAdvanced(other, @[step(ad.DLG_CLASS, opClick, ad.IDC_IMPORT),
                               step("#32770", opCommand, IDOK),             # "Imported." message box
                               step(ad.DLG_CLASS, opCommand, IDOK)])
    check other.userAgent == "Sample/2.0" and other.themeKind == tkCyberpunk
    check allUrls(other.feeds) == allUrls(cfg.feeds)
    check other.windowX == 7 and other.tickerWidth == 321
    removeFile(path)

  test "a cancelled file dialog changes nothing":
    ad.pickFile = proc(save: bool): string = ""
    var cfg = sample()
    let before = cfg
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_EXPORT),
                             step(ad.DLG_CLASS, opClick, ad.IDC_IMPORT),
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    var expected = before
    expected.autostart = cfg.autostart
    check cfg == expected

  test "Import refuses a file that is not a config":
    let path = getTempDir() / "midashigawa_dialog_notconfig.json"
    writeFile(path, "{\"hello\": 1}")
    gPicked = path
    ad.pickFile = proc(save: bool): string = gPicked
    var cfg = sample()
    let before = cfg
    check runAdvanced(cfg, @[step(ad.DLG_CLASS, opClick, ad.IDC_IMPORT),
                             step("#32770", opCommand, IDOK),               # "not a Midashigawa config file"
                             step(ad.DLG_CLASS, opCommand, IDOK)])
    var expected = before
    expected.autostart = cfg.autostart
    check cfg == expected
    removeFile(path)
    ad.pickFile = nil

# ── feed manager (modal) ──

proc runManager(feeds: var seq[FeedConfig], steps: seq[Step], timeout = 5,
                ua = "x", proxy = ""): bool =
  let ownerWindow = owner()
  var globalFilters, highlightKeywords: seq[string]
  startRobot(steps)
  result = showFeedManagerDialog(ownerWindow, feeds, globalFilters, highlightKeywords, timeout, ua, proxy)
  finishRobot()
  discard DestroyWindow(ownerWindow)

proc threeFeeds(): seq[FeedConfig] =
  @[newFeed("https://a.example/rss", "Alpha"), newFeed("https://b.example/rss"),
    newFeed("https://c.example/rss")]

suite "feed manager":
  test "OK without changes returns the same list":
    var feeds = threeFeeds()
    let before = feeds
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds == before

  test "every toolbar button is actually clickable, not covered by the panel behind it":
    # opCommand/opClick post synthetic messages straight to the dialog, so
    # they can't catch a sibling window drawn on top silently eating real
    # clicks (this happened once: the toolbar's background panel ended up
    # above the buttons in Z-order) -- this checks real screen hit-testing.
    var feeds = threeFeeds()
    check not runManager(feeds, @[
      # row 1 (not the first/last): Up and Down are both enabled, since
      # WindowFromPoint deliberately skips disabled windows (by design --
      # that's not the bug this guards against) and would otherwise mask a
      # real Z-order regression on whichever of the two happens to be enabled.
      step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_ADD),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_EDIT),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_DELETE),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_UP),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_DOWN),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_TOOLSMENU),
      step(fm.FM_CLASS, opCheckHitTest, fm.IDC_IEMENU),
      step(fm.FM_CLASS, opCommand, IDCANCEL)])
    check gLog.len == 0

  test "Cancel and closing discard every change":
    var feeds = threeFeeds()
    let before = feeds
    check not runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 0),
                                  step(fm.FM_CLASS, opCommand, fm.IDC_DELETE),
                                  step(fm.FM_CLASS, opCommand, IDCANCEL)])
    check feeds == before
    check not runManager(feeds, @[step(fm.FM_CLASS, opClose)])
    check feeds == before

  test "the enabled checkboxes are read back":
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opCheckRow, fm.IDC_LIST, n = 0, n2 = 0),
                              step(fm.FM_CLASS, opCheckRow, fm.IDC_LIST, n = 2, n2 = 0),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check not feeds[0].enabled and feeds[1].enabled and not feeds[2].enabled

  test "Move Up and Move Down reorder, and stop at the ends":
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 0),
                              step(fm.FM_CLASS, opCommand, fm.IDC_UP),      # already first: no-op
                              step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),
                              step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),
                              step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),    # already last: no-op
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check allUrls(feeds) == @["https://b.example/rss", "https://c.example/rss", "https://a.example/rss"]
    check runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 2),
                              step(fm.FM_CLASS, opCommand, fm.IDC_UP),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[1].url == "https://a.example/rss"

  test "reordering keeps the checkbox states with their feeds":
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opCheckRow, fm.IDC_LIST, n = 0, n2 = 0),
                              step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 0),
                              step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[1].url == "https://a.example/rss" and not feeds[1].enabled and feeds[0].enabled

  test "Delete removes the selected feed":
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opCommand, fm.IDC_DELETE),
                              step("#32770", opCommand, IDYES),   # "Delete Feed?" confirmation
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check allUrls(feeds) == @["https://a.example/rss", "https://c.example/rss"]

  test "the Delete key on the list does the same as the Delete button":
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opKeyDown, fm.IDC_LIST, n = VK_DELETE),
                              step("#32770", opCommand, IDYES),   # "Delete Feed?" confirmation
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check allUrls(feeds) == @["https://a.example/rss", "https://c.example/rss"]

  test "Add appends a feed with its name; a duplicate or invalid URL is refused":
    var feeds = threeFeeds()
    check runManager(feeds, @[
      step(fm.FM_CLASS, opCommand, fm.IDC_ADD),
      step(fm.EDIT_CLASS, opSetText, fm.IDC_URL, "https://new.example/feed.xml"),
      step(fm.EDIT_CLASS, opSetText, fm.IDC_NAME, "  New Feed  "),
      step(fm.EDIT_CLASS, opCommand, IDOK),
      step(fm.FM_CLASS, opCommand, fm.IDC_ADD),                            # duplicate
      step(fm.EDIT_CLASS, opSetText, fm.IDC_URL, "https://a.example/rss"),
      step(fm.EDIT_CLASS, opCommand, IDOK),
      step("#32770", opCommand, IDOK),                                     # "already in the list"
      step(fm.FM_CLASS, opCommand, fm.IDC_ADD),                            # invalid
      step(fm.EDIT_CLASS, opSetText, fm.IDC_URL, ""),
      step(fm.EDIT_CLASS, opCommand, IDOK),
      step("#32770", opCommand, IDOK),                                     # "enter an http(s) URL"
      step(fm.EDIT_CLASS, opCommand, IDCANCEL),
      step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds.len == 4
    check feeds[3].url == "https://new.example/feed.xml" and feeds[3].customName == "New Feed"
    check feeds[3].enabled and feeds[3].lastStatus == "Untested"

  test "Edit changes name and URL; a new URL resets status and title":
    var feeds = threeFeeds()
    feeds[1].lastStatus = "OK"; feeds[1].title = "Old Title"
    check runManager(feeds, @[
      step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
      step(fm.FM_CLASS, opCommand, fm.IDC_EDIT),
      step(fm.EDIT_CLASS, opSetText, fm.IDC_NAME, "Renamed"),
      step(fm.EDIT_CLASS, opCommand, IDOK),
      step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[1].customName == "Renamed" and feeds[1].url == "https://b.example/rss"
    check feeds[1].lastStatus == "OK" and feeds[1].title == "Old Title"      # same URL: kept
    check runManager(feeds, @[
      step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
      step(fm.FM_CLASS, opCommand, fm.IDC_EDIT),
      step(fm.EDIT_CLASS, opSetText, fm.IDC_URL, "https://elsewhere.example/rss"),
      step(fm.EDIT_CLASS, opCommand, IDOK),
      step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[1].url == "https://elsewhere.example/rss"
    check feeds[1].lastStatus == "Untested" and feeds[1].title == ""

  test "buttons that need a selection do nothing without one":
    var feeds: seq[FeedConfig]
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_DELETE),
                              step(fm.FM_CLASS, opCommand, fm.IDC_EDIT),
                              step(fm.FM_CLASS, opCommand, fm.IDC_UP),
                              step(fm.FM_CLASS, opCommand, fm.IDC_TESTSEL),
                              step(fm.FM_CLASS, opCommand, fm.IDC_TESTALL),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds.len == 0

  test "Export OPML writes a file Import OPML can read back":
    let path = getTempDir() / "midashigawa_dialog_export.opml"
    removeFile(path)
    gPicked = path
    fm.pickFile = proc(save: bool): string = gPicked
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_EXPORTOPML),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check fileExists(path) and isOpmlFile(path)
    check allUrls(loadOpmlFile(path)) == allUrls(feeds)
    removeFile(path)
    fm.pickFile = nil

  test "Import OPML merges new feeds and skips ones already present":
    let path = getTempDir() / "midashigawa_dialog_import.opml"
    saveOpmlFile(@[newFeed("https://a.example/rss", "Alpha"), newFeed("https://new.example/rss", "New")], path)
    gPicked = path
    fm.pickFile = proc(save: bool): string = gPicked
    var feeds = threeFeeds()
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_IMPORTOPML),
                              step("#32770", opCommand, IDOK),        # "N feed(s) imported" summary
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds.len == 4
    check feeds[3].url == "https://new.example/rss" and feeds[3].customName == "New"
    removeFile(path)
    fm.pickFile = nil

  test "Import OPML refuses a file that is not OPML":
    let path = getTempDir() / "midashigawa_dialog_notopml.opml"
    writeFile(path, "{\"hello\": 1}")
    gPicked = path
    fm.pickFile = proc(save: bool): string = gPicked
    var feeds = threeFeeds()
    let before = feeds
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_IMPORTOPML),
                              step("#32770", opCommand, IDOK),        # "not an OPML file"
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds == before
    removeFile(path)
    fm.pickFile = nil

  test "a cancelled OPML file dialog changes nothing":
    fm.pickFile = proc(save: bool): string = ""
    var feeds = threeFeeds()
    let before = feeds
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_EXPORTOPML),
                              step(fm.FM_CLASS, opCommand, fm.IDC_IMPORTOPML),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds == before
    fm.pickFile = nil

suite "feed manager: live tests":
  setup:
    let port = startServer()
    let base = "http://127.0.0.1:" & $port
  teardown:
    stopServer()

  test "Test All fills the Status column and learns each channel title":
    var feeds = @[newFeed(base & "/ok.rss"), newFeed(base & "/missing"), newFeed(base & "/bad.xml"),
                  newFeed(base & "/atom.xml", "Mine")]
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_TESTALL),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 0),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 2),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 3),
                              step(fm.FM_CLASS, opSleep, n = 200),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[0].lastStatus == "OK" and feeds[0].title == "Test Channel"
    check feeds[1].lastStatus == "404 Not Found"
    check feeds[2].lastStatus == "Not a valid feed"
    check feeds[3].lastStatus == "OK" and feeds[3].title == "Atom Channel" and feeds[3].customName == "Mine"

  test "Test Selected only tests the selected feed, using the given user agent":
    var feeds = @[newFeed(base & "/ok.rss"), newFeed(base & "/atom.xml")]
    check runManager(feeds, @[step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opCommand, fm.IDC_TESTSEL),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opSleep, n = 200),
                              step(fm.FM_CLASS, opCommand, IDOK)], ua = "ManagerTest/1")
    check feeds[0].lastStatus == "Untested"
    check feeds[1].lastStatus == "OK"
    check lastUserAgent() == "ManagerTest/1"

  test "a test result that arrives after the feed was moved still lands on the right feed":
    var feeds = @[newFeed(base & "/ok.rss"), newFeed(base & "/missing")]
    check runManager(feeds, @[step(fm.FM_CLASS, opCommand, fm.IDC_TESTALL),
                              step(fm.FM_CLASS, opSelectRow, fm.IDC_LIST, n = 0),
                              step(fm.FM_CLASS, opCommand, fm.IDC_DOWN),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 0),
                              step(fm.FM_CLASS, opWaitCell, fm.IDC_LIST, n = 1),
                              step(fm.FM_CLASS, opSleep, n = 300),
                              step(fm.FM_CLASS, opCommand, IDOK)])
    check feeds[0].url.endsWith("/missing") and feeds[0].lastStatus == "404 Not Found"
    check feeds[1].url.endsWith("/ok.rss") and feeds[1].lastStatus == "OK"

# ── debug window ──

suite "debug dialog":
  test "it shows the provided text, refreshes on demand and reports its size":
    var text = "first line\r\nsecond line"
    var reported: seq[(int, int)]
    showDebugDialog(0, proc(): string = text, 0, 0, proc(w, h: int) = reported.add((w, h)))
    pump(80)
    let h = win(dd.DLG_CLASS)
    check h != 0
    var buf: array[256, WCHAR]
    discard GetWindowTextW(GetDlgItem(h, dd.IDC_INFO), cast[LPWSTR](addr buf[0]), 255)
    check ($cast[WideCString](addr buf[0])).startsWith("first line")
    text = "changed"
    refreshDebugDialog()
    discard GetWindowTextW(GetDlgItem(h, dd.IDC_INFO), cast[LPWSTR](addr buf[0]), 255)
    check $cast[WideCString](addr buf[0]) == "changed"
    discard SetWindowPos(h, 0, 0, 0, 700, 500, SWP_NOMOVE or SWP_NOZORDER)
    discard SendMessageW(h, WM_EXITSIZEMOVE, 0, 0)
    check reported.len >= 1 and reported[^1][0] >= 600
    discard SendMessageW(h, WM_COMMAND, dd.IDC_CLOSE, 0)
    check win(dd.DLG_CLASS) == 0
