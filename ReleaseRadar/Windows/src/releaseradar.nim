## ReleaseRadar: software release and changelog monitor that lives in the system tray.
##
## Releases come from the feed daemon when it runs (`feeddaemonclient`, app id "releaseradar", delivery in
## feeds.db) and otherwise from the program's own fetch. Every release is classified (SECURITY / BREAKING /
## FEATURE / BUGFIX) and shown in a Direct2D drawer opened by a tray click or Ctrl+Alt+R.
##
##   releaseradar.exe              run in the tray
##   releaseradar.exe --selftest   open the drawer with sample data, print the open latency, exit
##   releaseradar.exe --shot FILE  same, and save a screenshot of the drawer as BMP
import std/[atomics, os, strutils, times]
import winim/lean
import winim/inc/shellapi
import feedlink, feedbackend, feedadapter
import rr/[classify, config, drawer, ingest, links, store, tray, trace, view]
import rr/win32/com

const
  WmLink = WM_APP + 2
  WmFetched = WM_APP + 3
  TimerFetch = 1
  TimerTrim = 2
  HotkeyId = 1
  MainClass = "ReleaseRadarMain"

var
  cfg: Config
  ui: Db                            # the UI thread's connection; worker threads open their own
  mainWnd: HWND
  dr: Drawer
  icons: TrayIcons
  statusText = ""
  daemonRowid = 0'i64
  fetchBusy: Atomic[bool]
  fetchThread: Thread[string]
  fetchDone: Channel[FetchReport]
  taskbarCreated: UINT
  feedsStamp = 0'i64
  fetchIdBefore = 0'i64

fetchDone.open()

proc setDpiAwareness(ctx: pointer): BOOL {.stdcall, dynlib: "user32", importc: "SetProcessDpiAwarenessContext".}
proc emptyWorkingSet(process: HANDLE): BOOL {.stdcall, dynlib: "kernel32", importc: "K32EmptyWorkingSet".}

proc openUrl(url: string) =
  if isWebUrl(url):
    discard ShellExecuteW(0, "open", url, nil, nil, SW_SHOWNORMAL)

proc refreshDrawer() =
  trace("refreshDrawer")
  dr.setReleases(if dr.v.showHistory: ui.recentReleases() else: ui.pendingReleases())

proc scheduleTrim() =
  ## Idle footprint: 3 s after the last activity the working set is given back to the OS; pages the next
  ## drawer opening needs fault in again within a millisecond or two. Re-arming restarts the countdown.
  discard SetTimer(mainWnd, TimerTrim, 3000, nil)

proc updateTray() =
  scheduleTrim()
  let n = ui.pendingCount()
  let tip = "ReleaseRadar — " & (if n == 0: "no pending releases" else: $n & " pending") &
            (if statusText.len > 0: "\n" & statusText else: "")
  trayUpdate(mainWnd, if n > 0: icons.alert else: icons.calm, tip)

proc feedsFile(): string = feedsFilePath(appDataDir())

proc syncFeeds(): bool =
  ## Picks up edits of feeds.txt; true if new apps were added.
  let path = feedsFile()
  let stamp = if fileExists(path): getLastModificationTime(path).toUnix else: 0'i64
  if stamp == feedsStamp: return false
  feedsStamp = stamp
  result = ui.syncFeedsFile(path) > 0
  if result: linkSetFeeds(feedEntries(ui))

# ---- own fetch -------------------------------------------------------------------------------------------

proc fetchMain(path: string) {.thread.} =
  {.cast(gcsafe).}:
    var rep: FetchReport
    try:
      let db = openStore(path)
      rep = fetchAll(db, stateFile = parentDir(path) / FeedStateFile)
      db.close()
    except CatchableError as e:
      rep.failed = 1
      rep.firstError = e.msg.splitLines()[0]
    fetchDone.send(rep)
    discard PostMessageW(mainWnd, WmFetched, 0, 0)

proc startFetch() =
  if fetchBusy.exchange(true): return
  fetchIdBefore = ui.maxReleaseId()
  statusText = "Built-in fetch running ..."
  updateTray()
  createThread(fetchThread, fetchMain, dbPath())

# ---- news ------------------------------------------------------------------------------------------------

proc announce(fresh: seq[Release]) =
  ## Balloon for new SECURITY / BREAKING releases.
  if not cfg.notify: return
  var lines: seq[string]
  for r in fresh:
    let urgent = r.tags * {tgSecurity, tgBreaking}
    if urgent.card == 0: continue
    lines.add r.appName & (if r.version.len > 0: " " & r.version else: "") & "  " & labels(urgent)
    if lines.len == 3: break
  if lines.len > 0: trayBalloon(mainWnd, "New important releases", lines.join("\n"))

proc afterNewData(idBefore: int64, added: int) =
  if added > 0:
    refreshDrawer()
    if idBefore > 0: announce(ui.pendingSince(idBefore))
  updateTray()

proc onFetched() =
  joinThread(fetchThread)
  fetchBusy.store(false)
  let rep = fetchDone.tryRecv().msg
  statusText = if rep.failed > 0 and rep.firstError.len > 0: "Built-in fetch · error: " & rep.firstError
               else: "Built-in fetch · " & $rep.fetched & " feeds"
  afterNewData(fetchIdBefore, rep.added)

proc onLinkEvents() =
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    if ev.status.len > 0: statusText = ev.status
    if ev.feedsChanged and ui.adoptDaemonFeeds(ev.feeds): refreshDrawer()
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch()
    if ev.newData or (ev.modeChanged and ev.mode == fmDaemon):
      let before = ui.maxReleaseId()
      let (rows, last) = drainDaemonRows(config.appDataDir() / "feeds.db", daemonRowid)
      daemonRowid = last
      let added = ui.ingestDaemonRows(rows)
      if ev.newData: linkAck(ev.upTo)         # only after the rows are committed
      afterNewData(before, added)
    updateTray()

proc checkNow() =
  discard syncFeeds()
  linkRefresh()
  if linkBuiltinActive(): startFetch()

proc applyAction(a: Action) =
  let i = block:
    var k = -1
    for j, r in dr.v.all:
      if r.id == a.id: k = j
    k
  case a.kind
  of akOpen, akDiff:
    if i < 0: return
    let rel = dr.v.all[i]
    openUrl(if a.kind == akOpen: rel.link else: diffUrl(rel.link, ui.previousLink(rel)))
    if not rel.seen:
      ui.markSeen(rel.id)
      if dr.v.selectedId == rel.id: dr.v.removeSelected()
  of akMarkSeen:
    if i < 0 or dr.v.all[i].seen: return
    ui.markSeen(a.id)
    if dr.v.selectedId == a.id: dr.v.removeSelected()
  of akMarkAll:
    ui.markAllSeen()
    refreshDrawer()
  of akToggleHistory:
    dr.v.showHistory = not dr.v.showHistory
    refreshDrawer()
  else: discard
  updateTray()

# ---- window ----------------------------------------------------------------------------------------------

proc quit(hwnd: HWND) =
  trayRemove(hwnd)
  stopLink()
  PostQuitMessage(0)

proc onTrayMenu(hwnd: HWND) =
  let apps = ui.listApps()
  let cmd = showMenu(hwnd, apps, ui.pendingCount())
  case cmd
  of 0: discard
  of MenuOpen:
    refreshDrawer()
    dr.show()
  of MenuEditFeeds:
    discard syncFeeds()                       # makes sure the file exists
    discard ShellExecuteW(0, "open", "notepad.exe", feedsFile(), nil, SW_SHOWNORMAL)
  of MenuCheck: checkNow()
  of MenuMarkAll:
    ui.markAllSeen()
    refreshDrawer()
    updateTray()
  of MenuQuit: quit(hwnd)
  else:
    let k = cmd - MenuAppBase
    if k in 0 ..< apps.len:
      ui.setAppEnabled(apps[k].id, not apps[k].enabled)
      linkSetFeeds(feedEntries(ui))
      refreshDrawer()
      updateTray()

proc mainProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WmTray:
    trace("WmTray " & $LOWORD(lParam))
    case LOWORD(lParam)
    of WM_LBUTTONUP:
      if not dr.isVisible: refreshDrawer()
      dr.toggle()
    of WM_RBUTTONUP, WM_CONTEXTMENU: onTrayMenu(hwnd)
    else: discard
    return 0
  of WmLink:
    onLinkEvents()
    return 0
  of WmFetched:
    onFetched()
    return 0
  of WM_HOTKEY:
    if not dr.isVisible: refreshDrawer()
    dr.toggle()
    return 0
  of WM_TIMER:
    if wParam == TimerTrim:
      discard KillTimer(hwnd, TimerTrim)
      if not dr.isVisible: discard emptyWorkingSet(GetCurrentProcess())
    elif wParam == TimerFetch:
      discard syncFeeds()
      ui.prune(cfg.keepDays)
      if linkBuiltinActive(): startFetch()
    return 0
  of WM_DESTROY:
    PostQuitMessage(0)
    return 0
  else:
    if msg == taskbarCreated and msg != 0:      # Explorer restarted: the icon is gone
      discard trayAdd(hwnd, icons.calm, "ReleaseRadar")
      updateTray()
      return 0
  DefWindowProcW(hwnd, msg, wParam, lParam)

# ---- self test ------------------------------------------------------------------------------------------

proc sampleReleases(): seq[Release] =
  let now = nowUnix()
  proc mk(id: int64, app, ver, title, body: string, tags: TagSet, ageH: int64): Release =
    Release(id: id, appId: id, appName: app, version: ver, title: title, body: body, tags: tags,
            published: now - ageH * 3600, link: "https://github.com/x/y/releases/tag/" & ver)
  @[mk(1, "nim-lang/Nim", "v2.2.0", "Nim v2.2.0 Released",
       "Fixes critical memory leak in asyncnet. Added new D2D bindings and a faster hash table. The old `system.toSeq` was removed.",
       classify("", "Fixes critical memory leak in asyncnet. Added new D2D bindings. removed"), 2),
    mk(2, "git-for-windows/git", "v2.47.1", "Git for Windows v2.47.1",
       "Security update: addresses CVE-2024-50349 and CVE-2024-52006 (credential prompt escapes).", {tgSecurity, tgBugfix}, 9),
    mk(3, "microsoft/terminal", "v1.22", "Windows Terminal 1.22 Preview",
       "New: tab tear-off, command palette improvements. Breaking: the legacy settings.json schema is no longer supported.",
       {tgFeature, tgBreaking}, 30),
    mk(4, "wordpress/akismet", "5.3.4", "Akismet 5.3.4", "Bug fixes and minor improvements.", {tgBugfix}, 100),
    mk(5, "valve/steam", "Patch", "Counter-Strike 2 update", "", {}, 200)]

proc runSelfTest(shotPath: string, detail: bool) =
  dr = newDrawer(proc (a: Action) = discard)
  dr.v.setReleases(sampleReleases())
  dr.show()
  var m: MSG
  let t0 = GetTickCount64()
  while GetTickCount64() - t0 < 400:
    while PeekMessageW(addr m, 0, 0, 0, PM_REMOVE) != 0:
      discard TranslateMessage(addr m)
      discard DispatchMessageW(addr m)
    Sleep(5)
  echo "drawer first open (cold, includes DirectWrite/font warm-up): ", dr.lastOpenMs, " ms"
  for round in 1 .. 3:                  # warm opens: what a tray click or the hotkey costs
    dr.hide()
    Sleep(50)
    dr.show()
    let t1 = GetTickCount64()
    while GetTickCount64() - t1 < 150:
      while PeekMessageW(addr m, 0, 0, 0, PM_REMOVE) != 0:
        discard TranslateMessage(addr m)
        discard DispatchMessageW(addr m)
      Sleep(1)
    echo "drawer warm open #", round, ": ", dr.lastOpenMs, " ms (paint ", dr.lastPaintMs, " ms)"
  if detail:
    discard dr.v.key(0x27)              # Right: detail view of the selected release
    discard InvalidateRect(dr.hwnd, nil, FALSE)
    var mm: MSG
    let t2 = GetTickCount64()
    while GetTickCount64() - t2 < 300:
      while PeekMessageW(addr mm, 0, 0, 0, PM_REMOVE) != 0:
        discard TranslateMessage(addr mm)
        discard DispatchMessageW(addr mm)
      Sleep(5)
  if shotPath.len > 0:
    var r: RECT
    discard GetWindowRect(dr.hwnd, addr r)
    let w = r.right - r.left
    let h = r.bottom - r.top
    let screen = GetDC(0)
    let mem = CreateCompatibleDC(screen)
    let bmp = CreateCompatibleBitmap(screen, w, h)
    discard SelectObject(mem, bmp)
    discard BitBlt(mem, 0, 0, w, h, screen, r.left, r.top, SRCCOPY or CAPTUREBLT)
    var bi: BITMAPINFOHEADER
    bi.biSize = DWORD(sizeof(bi)); bi.biWidth = w; bi.biHeight = h; bi.biPlanes = 1; bi.biBitCount = 24
    let stride = ((w * 3 + 3) div 4) * 4
    var pix = newString(stride * h)
    discard GetDIBits(mem, bmp, 0, UINT(h), addr pix[0], cast[ptr BITMAPINFO](addr bi), DIB_RGB_COLORS)
    var fh: BITMAPFILEHEADER
    fh.bfType = 0x4D42
    fh.bfOffBits = DWORD(sizeof(fh) + sizeof(bi))
    fh.bfSize = fh.bfOffBits + DWORD(pix.len)
    var f = open(shotPath, fmWrite)
    discard f.writeBuffer(addr fh, sizeof(fh))
    discard f.writeBuffer(addr bi, sizeof(bi))
    discard f.writeBuffer(addr pix[0], pix.len)
    f.close()
    echo "screenshot: ", shotPath

# ---- start ------------------------------------------------------------------------------------------------

proc main() =
  discard setDpiAwareness(cast[pointer](-4))   # per-monitor v2
  let args = commandLineParams()
  if "--selftest" in args or "--shot" in args:
    let k = args.find("--shot")
    runSelfTest(if k >= 0 and k + 1 < args.len: args[k + 1] else: "", "--detail" in args)
    return
  let mutex = CreateMutexW(nil, TRUE, "Local\\ReleaseRadarSingleton")
  if GetLastError() == ERROR_ALREADY_EXISTS:
    return
  cfg = loadConfig()
  createDir(appDataDir())
  ui = openStore(dbPath())
  discard ui.syncFeedsFile(feedsFile())
  feedsStamp = getLastModificationTime(feedsFile()).toUnix
  ui.prune(cfg.keepDays)

  let cls = newWideCString(MainClass)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = mainProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.lpszClassName = cls
  discard RegisterClassExW(addr wc)
  mainWnd = CreateWindowExW(WS_EX_TOOLWINDOW, cls, newWideCString("ReleaseRadar"), WS_POPUP, 0, 0, 0, 0, 0, 0,
                            wc.hInstance, nil)
  taskbarCreated = RegisterWindowMessageW("TaskbarCreated")
  icons = makeIcons()
  try:
    dr = newDrawer(applyAction)
    dr.onHidden = scheduleTrim
  except GfxError as e:
    discard MessageBoxW(0, newWideCString("Direct2D is not available: " & e.msg), "ReleaseRadar", MB_ICONERROR)
    return
  refreshDrawer()
  discard trayAdd(mainWnd, if ui.pendingCount() > 0: icons.alert else: icons.calm, "ReleaseRadar")
  updateTray()
  if cfg.hotkeyVk != 0:
    if RegisterHotKey(mainWnd, HotkeyId, UINT(cfg.hotkeyMod or 0x4000), UINT(cfg.hotkeyVk)) == 0:
      trayBalloon(mainWnd, "ReleaseRadar", "The global hotkey is taken by another program; use the tray icon.")
  discard SetTimer(mainWnd, TimerFetch, UINT(cfg.intervalMin * 60_000), nil)
  startLink(LinkConfig(appId: DaemonAppId, workDir: appDataDir(), intervalMinutes: cfg.intervalMin, maxAgeDays: 0,
                       setting: (if cfg.feedDaemon == "never": dsNever else: dsAuto), feeds: feedEntries(ui),
                       hwnd: int(mainWnd), msg: uint32(WmLink)))
  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    discard TranslateMessage(addr m)
    discard DispatchMessageW(addr m)
  ui.close()
  discard ReleaseMutex(mutex)

main()
