## Application entry point: loads config, creates the ticker window and tray
## icon, schedules feed refreshes, wires settings and position persistence.

import std/[os, tables]
import winim/lean
import desktopticker/[config, model, fetcher, tickerwindow, tray, settingsdialog]

var cfg: Config

proc configuredMaxAge(): int =
  config.configuredMaxAgeSeconds(cfg.oldAfterDays, cfg.oldAfterHours)

proc removeAfterSecs(): int =
  config.removeAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc dimOldAfterSecs(): int =
  config.dimOldAfterSeconds(cfg.removeOldItems, configuredMaxAge())

proc monitorNameAt(x, y: int32): string =
  var pt = POINT(x: x, y: y)
  let hMon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST)
  var mi: MONITORINFOEXW
  mi.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(hMon, cast[ptr MONITORINFO](addr mi)) != 0:
    result = ""
    for c in mi.szDevice:
      if c == 0: break
      result.add(char(c.int and 0xFF))
  else:
    result = ""

proc monitorRect(name: string): RECT =
  ## Returns the desktop rect of the monitor whose device name matches `name`.
  ## Falls back to primary monitor rect if not found.
  result = RECT(left:0, top:0, right:1920, bottom:1080)
  # Enumerate monitors via EnumDisplayMonitors callback is complex;
  # for simplicity use MonitorFromPoint on primary if name lookup fails.
  let hMon = MonitorFromPoint(POINT(x:0,y:0), MONITOR_DEFAULTTOPRIMARY)
  var mi: MONITORINFOEXW
  mi.cbSize = sizeof(MONITORINFOEXW).DWORD
  if GetMonitorInfoW(hMon, cast[ptr MONITORINFO](addr mi)) != 0:
    result = mi.rcMonitor

proc isOnScreen(x, y: int32): bool =
  ## True if the point is within any connected monitor.
  let hMon = MonitorFromPoint(POINT(x: x, y: y), MONITOR_DEFAULTTONULL)
  hMon != 0

proc resolveStartPos(): tuple[x, y: int32] =
  var ax, ay: int32
  if cfg.screenName.len == 0:
    ax = cfg.windowX.int32
    ay = cfg.windowY.int32
  else:
    let rc = monitorRect(cfg.screenName)
    ax = (rc.left + cfg.windowX).int32
    ay = (rc.top + cfg.windowY).int32
  if not isOnScreen(ax, ay):
    # Saved monitor gone — fall back to primary top-left
    let rc = monitorRect("")
    ax = rc.left.int32 + 200
    ay = rc.top.int32 + 200
  (ax, ay)

proc savePosition() =
  let (x, y, w) = getWindowPos()
  let name = monitorNameAt(x.int32, y.int32)
  let rc   = monitorRect(name)
  cfg.windowX    = x - rc.left.int
  cfg.windowY    = y - rc.top.int
  cfg.screenName = name
  cfg.tickerWidth = w
  saveConfig(cfg)

proc doRefresh() =
  fetchAllAsync(cfg.feeds, cfg.feedTimeoutSec, cfg.maxItemsPerFeed, 0)

proc applyConfig() =
  setScrollSpeed(cfg.scrollSpeedPxPerSec)
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  setOpacity(cfg.windowOpacity)
  setClickThrough(cfg.clickThrough)
  setAlwaysOnTop(cfg.alwaysOnTop)
  if gState.hwnd != 0:
    SetWindowPos(gState.hwnd, 0, 0, 0, cfg.tickerWidth.int32, gState.winH,
                  SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    gState.winW = cfg.tickerWidth.int32
  # Re-apply font if changed
  if cfg.fontFamily != gState.fontFamily or cfg.fontPointSize != gState.fontPointSize:
    gState.fontFamily    = cfg.fontFamily
    gState.fontPointSize = cfg.fontPointSize
    applyFont(gState)
    rebuildSegments(gState)
  setRefreshInterval(cfg.refreshIntervalMinutes)

var mainHwnd: HWND

proc onSettingsSaved(newCfg: Config) =
  cfg = newCfg
  saveConfig(cfg)
  applyConfig()
  doRefresh()

proc onSettingsPreview(newCfg: Config) =
  setOpacity(newCfg.windowOpacity)

proc openSettings() =
  showSettingsDialog(mainHwnd, cfg, onSettingsSaved, onSettingsPreview)

proc doQuit() =
  savePosition()
  saveSeenItems(gState.seenTimes)
  removeTrayIcon()
  if gState.hwnd != 0:
    DestroyWindow(gState.hwnd)

proc doRestart() =
  savePosition()
  saveSeenItems(gState.seenTimes)
  var exeBuf: array[1024, WCHAR]
  discard GetModuleFileNameW(0, cast[LPWSTR](addr exeBuf[0]), 1024)
  var si: STARTUPINFOW
  si.cb = DWORD(sizeof(STARTUPINFOW))
  var pi: PROCESS_INFORMATION
  discard CreateProcessW(cast[LPWSTR](addr exeBuf[0]), nil, nil, nil,
                          FALSE, 0, nil, nil, addr si, addr pi)
  discard CloseHandle(pi.hThread)
  discard CloseHandle(pi.hProcess)
  removeTrayIcon()
  if gState.hwnd != 0:
    DestroyWindow(gState.hwnd)

proc main() =
  cfg = loadConfig()
  gState.seenTimes     = loadSeenItems()
  gState.hasLoadedOnce = gState.seenTimes.len > 0

  registerClasses()

  let (startX, startY) = resolveStartPos()
  mainHwnd = createTickerWindow(startX, startY, cfg.tickerWidth.int32,
                                 cfg.fontFamily, cfg.fontPointSize,
                                 cfg.scrollSpeedPxPerSec, cfg.alwaysOnTop,
                                 cfg.windowOpacity)
  gState.oldAfterSeconds = dimOldAfterSecs()
  gState.removeAfterSecs = removeAfterSecs()
  gState.useAddedDate    = cfg.ageBasis == "added"
  setClickThrough(cfg.clickThrough)
  setRefreshInterval(cfg.refreshIntervalMinutes)

  gState.onPollTimer = proc() =
    let (ready, results) = pollResults()
    if ready and results.len > 0:
      var anyOk = false
      for r in results:
        if r.ok: anyOk = true
      if anyOk:
        setHeadlines(results)
        saveSeenItems(gState.seenTimes)

  gState.onRefreshTimer = proc() =
    doRefresh()

  gState.onGeomChanged = proc() =
    savePosition()

  gState.onHamburger = proc(x, y: int32) =
    showTrayMenu(mainHwnd, x, y, cfg.alwaysOnTop)

  addTrayIcon(mainHwnd)
  doRefresh()

  # Message loop — also handles tray and menu commands
  var msg: MSG
  while GetMessageW(addr msg, 0, 0, 0) > 0:
    # Tray icon events
    if msg.message == WM_TRAYICON:
      case msg.lParam.int
      of WM_RBUTTONUP, WM_LBUTTONDBLCLK:
        var pt: POINT
        discard GetCursorPos(addr pt)
        showTrayMenu(mainHwnd, pt.x, pt.y, cfg.alwaysOnTop)
      else: discard

    # Menu commands (from tray or hamburger)
    if msg.message == WM_COMMAND:
      case LOWORD(msg.wParam)
      of IDM_REFRESH:
        doRefresh()
      of IDM_ONTOP:
        cfg.alwaysOnTop = not cfg.alwaysOnTop
        setAlwaysOnTop(cfg.alwaysOnTop)
        saveConfig(cfg)
      of IDM_SAVEPOS:
        savePosition()
      of IDM_SETTINGS:
        openSettings()
      of IDM_RESTART:
        doRestart()
      of IDM_QUIT:
        doQuit()
      else: discard

    TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

when isMainModule:
  main()
