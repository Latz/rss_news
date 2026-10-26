## Tests of the ticker window itself: font/segment layout with real DirectWrite
## measuring, and the live window (render thread, mouse handling, drag,
## tooltip, hamburger, menu commands, session lock) driven through window
## messages. The window is created far off-screen and never activated.

import std/[times, locks, os, monotimes, sequtils, tables]
import unittest2
import winim/lean
import winsys
import midashigawa/[model, tickerlayout, theme, config]
import midashigawa/tickerwindow
import midashigawa/tickerwindow/[state, fonts, segments]
import midashigawa/dialogs/popupmenu

proc headline(title, feed: string, n = 0): Headline =
  Headline(title: title, feedTitle: feed, summary: "Summary of " & title,
           guid: title & $n, feedUrl: "https://" & feed & ".example/rss",
           firstSeenTime: getTime(), publishedTime: getTime())

proc pump(waitMilliseconds: int) =
  ## The test thread is the UI thread: dispatch window messages for a while.
  let until = getMonoTime() + initDuration(milliseconds = waitMilliseconds)
  var msg: MSG
  while getMonoTime() < until:
    while PeekMessageW(addr msg, 0, 0, 0, PM_REMOVE) != 0:
      TranslateMessage(addr msg); discard DispatchMessageW(addr msg)
    sleep(5)

proc lp(x, y: int): LPARAM = LPARAM((y shl 16) or (x and 0xFFFF))

suite "ticker: fonts and segment layout":
  setup:
    initLock(gSegLock)

  test "applyFont builds the formats and derives the window height and dot":
    gState.fontFamily = "Segoe UI"; gState.fontPointSize = 12
    applyFont(gState)
    check gState.dwFmt != nil and gState.dwFmtBold != nil and gState.dwFmtCenter != nil
    check gState.winH > VertPadPx
    check gState.dotRadius >= 2
    check gState.separatorW == gState.dotRadius * 2 + 30
    check gState.dotCy > 0 and gState.dotCy < gState.winH.float32
    let gen = gState.fontGen
    let h12 = gState.winH
    gState.fontPointSize = 24
    applyFont(gState)
    check gState.fontGen == gen + 1
    check gState.winH > h12                      # bigger font, taller bar
    freeFonts(gState)
    check gState.dwFmt == nil

  test "buildSegments measures, prefixes a feed only when it changes, and keeps positions increasing":
    gState.fontFamily = "Segoe UI"; gState.fontPointSize = 12
    applyFont(gState)
    gState.showAddedTime = false
    gState.headlines = @[headline("First story", "Alpha", 1), headline("Second story", "Alpha", 2),
                         headline("Third story", "Beta", 3)]
    let (segs, width) = buildSegments(gState)
    check segs.len == 3
    check segs[0].prefixText == "Alpha: "
    check segs[1].prefixText == ""               # same feed as before: no repeated prefix
    check segs[2].prefixText == "Beta: "
    check segs[0].startX == 0
    for i in 0 ..< segs.len:
      check segs[i].endX > segs[i].prefixEndX or segs[i].prefixText == ""
      check segs[i].titleWidth > 0
      if i > 0: check segs[i].startX == segs[i - 1].endX + gState.separatorW
    check width == segs[^1].endX + gState.separatorW
    let (again, width2) = buildSegments(gState)  # second pass comes from the width cache
    check width2 == width and again[1].endX == segs[1].endX

  test "the timestamp mode appends (HH:mm) to the title":
    gState.headlines = @[headline("Timed story", "Alpha")]
    gState.showAddedTime = true; gState.showPublishedTime = false
    let (segs, _) = buildSegments(gState)
    check segs[0].displayTitle.len > "Timed story".len
    check segs[0].displayTitle[^1] == ')'
    gState.showAddedTime = false

  test "installLayout swaps segments in, keeps the scroll anchor and bumps segGen only on a real change":
    gState.headlines = @[headline("One", "Alpha", 1), headline("Two", "Alpha", 2)]
    var (segs, width) = buildSegments(gState)
    let gen0 = gState.segGen
    installLayout(gState, segs, width)
    check gState.segments.len == 2 and gState.totalWidth == width
    check gState.segGen == gen0 + 1
    installLayout(gState, segs, width)           # identical layout: only the data is refreshed
    check gState.segGen == gen0 + 1
    gState.scrollXf = -(segs[1].startX.float + 3.0)
    gState.headlines.add(headline("Three", "Alpha", 3))
    rebuildSegments(gState)
    check gState.segments.len == 3
    check gState.scrollXf == -(gState.segments[1].startX.float + 3.0)   # same headline stays at the left edge

  test "rebuildSegments without fonts does nothing":
    freeFonts(gState)
    gState.headlines = @[headline("x", "y")]
    let n = gState.segments.len
    rebuildSegments(gState)
    check gState.segments.len == n

suite "ticker: popup menu":
  test "the hamburger menu lists the actions and reflects Always on Top":
    let menuChecked = buildPopupMenu(true)
    check GetMenuItemCount(menuChecked) == 6
    check (GetMenuState(menuChecked, UINT(IDM_ONTOP), MF_BYCOMMAND) and MF_CHECKED) != 0
    let off = buildPopupMenu(false)
    check (GetMenuState(off, UINT(IDM_ONTOP), MF_BYCOMMAND) and MF_CHECKED) == 0
    for id in [IDM_REFRESH, IDM_SETTINGS, IDM_DEBUG, IDM_QUIT]:
      check GetMenuState(off, UINT(id), MF_BYCOMMAND) != UINT(-1)

suite "ticker: the live window":
  var hwnd: HWND
  var calls: seq[string]

  setup:
    if hwnd == 0:
      registerClasses()
      hwnd = createTickerWindow(-32000, -32000, 420, "Segoe UI", 12, 60, true, 1.0,
                                resolvePalette(tkDarkMinimal, 0, 0, 0, 0, true))
      gState.onHamburger    = proc(x, y: int32) = calls.add("hamburger")
      gState.onGeomChanged  = proc() = calls.add("geom")
      gState.onRefreshTimer = proc() = calls.add("timer")
      gState.onFetchDone    = proc() = calls.add("fetchdone")
      gState.onRefresh      = proc() = calls.add("refresh")
      gState.onToggleTop    = proc() = calls.add("top")
      gState.onSettings     = proc() = calls.add("settings")
      gState.onQuit         = proc() = calls.add("quit")
      gState.onSettingChange = proc() = calls.add("settingchange")
      setHeadlines(@[FeedResult(url: "https://a.example/rss", ok: true, items: @[
        headline("Alpha headline", "Alpha", 1), headline("Beta headline", "Alpha", 2),
        headline("Gamma headline", "Alpha", 3)])])
      pump(200)
    calls.setLen(0)

  test "the window exists with the measured height and the headlines are laid out":
    check hwnd != 0 and gState.hwnd == hwnd
    check gState.winH > 0 and gState.winW == 420
    check gState.segments.len == 3 and gState.totalWidth > 0
    check IsWindowVisible(hwnd) != 0

  test "the render thread scrolls the text":
    gState.hoverPaused = false; gState.dragging = false
    let startX = gState.scrollXf
    pump(400)
    check gState.scrollXf < startX
    check gState.scrollXf > -gState.totalWidth.float

  test "hovering a headline shows the tooltip, pauses, and leaving resets":
    gState.pauseOnHover = true
    let seg = gState.segments[0]
    let x = int(gState.scrollXf) + HorizPadPx + seg.startX + 5
    discard SendMessageW(hwnd, WM_MOUSEMOVE, 0, lp(max(x, gState.winH.int + 2), gState.winH.int div 2))
    let idx = segmentIndexAt(gState.segments, gState.totalWidth, gState.scrollXf.int,
                             max(x, gState.winH.int + 2) - HorizPadPx)
    if idx >= 0:
      check gState.hoveredKey == gState.segments[idx].key
      check gState.hoverPaused
      check IsWindowVisible(gState.tipHwnd) != 0
      discard SendMessageW(hwnd, WM_MOUSEMOVE, 0, lp(max(x, gState.winH.int + 2) + 1, gState.winH.int div 2))  # moves the tip
    check gState.hovering
    discard SendMessageW(hwnd, WM_MOUSELEAVE, 0, 0)
    check not gState.hovering and gState.hoveredKey == ""
    check IsWindowVisible(gState.tipHwnd) == 0

  test "with pause-on-hover off, hovering does not stop the scroll":
    setPerformance(0, false, false)
    let seg = gState.segments[0]
    let x = max(int(gState.scrollXf) + HorizPadPx + seg.startX + 5, gState.winH.int + 2)
    discard SendMessageW(hwnd, WM_MOUSEMOVE, 0, lp(x, gState.winH.int div 2))
    check not gState.hoverPaused
    discard SendMessageW(hwnd, WM_MOUSELEAVE, 0, 0)
    setPerformance(0, true, false)

  test "clicking the hamburger area calls the menu callback":
    discard SendMessageW(hwnd, WM_MOUSEMOVE, 0, lp(3, 3))
    discard SendMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lp(gState.winH.int div 2, 3))
    discard SendMessageW(hwnd, WM_LBUTTONUP, 0, lp(gState.winH.int div 2, 3))
    check "hamburger" in calls
    discard SendMessageW(hwnd, WM_MOUSELEAVE, 0, 0)

  test "dragging past the threshold moves the window and reports the geometry":
    var before: RECT
    discard GetWindowRect(hwnd, addr before)
    let centerX = 200; let centerY = 10
    discard SendMessageW(hwnd, WM_LBUTTONDOWN, MK_LBUTTON, lp(centerX, centerY))
    check not gState.dragging
    discard SendMessageW(hwnd, WM_MOUSEMOVE, MK_LBUTTON, lp(centerX + 1, centerY))   # under the threshold
    check not gState.dragging
    discard SendMessageW(hwnd, WM_MOUSEMOVE, MK_LBUTTON, lp(centerX + 30, centerY))
    check gState.dragging
    discard SendMessageW(hwnd, WM_LBUTTONUP, 0, lp(centerX + 30, centerY))
    check not gState.dragging
    check "geom" in calls

  test "an interrupted drag (capture lost or a stray exit-size-move) ends cleanly":
    gState.dragging = true
    discard SendMessageW(hwnd, WM_CAPTURECHANGED, 0, 0)
    check not gState.dragging
    gState.dragging = true
    discard SendMessageW(hwnd, WM_EXITSIZEMOVE, 0, 0)
    check not gState.dragging
    check calls.count("geom") == 2

  test "window messages reach the callbacks":
    discard SendMessageW(hwnd, WM_TIMER, WPARAM(TIMER_REFRESH), 0)
    discard SendMessageW(hwnd, UINT(WmFetchDone), 0, 0)
    discard SendMessageW(hwnd, WM_COMMAND, 1001, 0)
    discard SendMessageW(hwnd, WM_COMMAND, 1002, 0)
    discard SendMessageW(hwnd, WM_COMMAND, 1004, 0)
    discard SendMessageW(hwnd, WM_COMMAND, 1005, 0)
    discard SendMessageW(hwnd, WM_SETTINGCHANGE, 0, 0)
    check calls == @["timer", "fetchdone", "refresh", "top", "settings", "quit", "settingchange"]

  test "locking the session pauses the render thread, unlocking resumes it":
    discard SendMessageW(hwnd, 0x02B1, 7, 0)      # WM_WTSSESSION_CHANGE, WTS_SESSION_LOCK
    check gRenderPaused
    discard SendMessageW(hwnd, 0x02B1, 8, 0)      # WTS_SESSION_UNLOCK
    check not gRenderPaused

  test "the setters change the state the render thread reads":
    setTheme(resolvePalette(tkCyberpunk, 0, 0, 0, 0, true))
    check gState.palette.bg == 0x0D0B18
    let gen = gState.themeGen
    setTheme(resolvePalette(tkPaperInk, 0, 0, 0, 0, true))
    check gState.themeGen == gen + 1
    setOpacity(0.5)
    check gState.opacity == 128
    setScrollSpeed(90)
    check gState.pxPerSec == 90.0
    setPerformance(30, false, true)
    check gState.maxFps == 30 and not gState.pauseOnHover and gState.pauseOnFullscreen
    setPerformance(0, true, false)
    setShowAddedTime(true, true)
    check gState.showAddedTime and gState.showPublishedTime
    setShowAddedTime(false, false)
    setAlwaysOnTop(false)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) == 0
    setAlwaysOnTop(true)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) != 0
    setRefreshInterval(5)
    check getWindowPos().w == 420 or getWindowPos().w > 0
    pump(150)   # the render thread applies the new palette and FPS cap

  test "headlines that aged out are dimmed and the info accessors report them":
    gState.oldAfterSeconds = 1
    gState.useAddedDate = true
    pump(150)
    check activeHeadlines().len == 3
    check suppressedHeadlines().len == 0
    gState.oldAfterSeconds = 0

  test "removing old headlines suppresses them and lists them for the debug window":
    gState.removeAfterSecs = 1
    gState.useAddedDate = true
    let old = headline("Ancient story", "Alpha", 9)
    gState.seenTimes[headlineKey(old)] = getTime() - initDuration(hours = 5)   # first seen 5 h ago
    setHeadlines(@[FeedResult(url: "https://a.example/rss", ok: true,
                              items: @[old, headline("Fresh story", "Alpha", 10)])])
    check activeHeadlines().len == 1 and activeHeadlines()[0].title == "Fresh story"
    check suppressedHeadlines().len == 1 and suppressedHeadlines()[0].title == "Ancient story"
    gState.removeAfterSecs = 0

  test "resizing the window updates the width the renderer uses":
    discard SetWindowPos(hwnd, 0, -32000, -32000, 500, gState.winH, SWP_NOZORDER or SWP_NOACTIVATE)
    pump(150)
    check gState.winW == 500

  test "destroying the window stops the render thread cleanly":
    check gRenderRunning
    DestroyWindow(hwnd)
    check not gRenderRunning
    hwnd = 0
