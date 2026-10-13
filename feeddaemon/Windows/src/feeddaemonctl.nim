## feeddaemonctl - control window for the feeddaemon.
##
## Shows whether the FeedDaemon service is installed/running, starts/stops/installs/removes it (through a UAC prompt,
## the window itself runs unelevated), lists the programs registered at the daemon with their delivery status and the
## feeds of the selected one, and can trigger "refresh now". Talks to the daemon over its pipe from a background
## thread (daemonclient blocks for up to 2 s); the window never freezes when the daemon is down or busy.
##
## `status` only returns the apps of the calling user, so this window shows the apps of the user it runs as.
##
## One tab per daemon: "Local" (the pipe daemon, with the service buttons) plus one tab per external daemon (the Linux
## feeddaemon over HTTP, POST <url>/rpc with a bearer token). External daemons are kept in
## %APPDATA%\FeedDaemon\feeddaemonctl.json (name, url, token, insecure). A token only shows its own program and cannot
## change the daemon's config, so an external tab lists that one program and has a read-only retention field.
import std/[json, os, times, locks, atomics, strutils]
import winim/lean
import winim/inc/[commctrl, winsvc, shellapi]
import daemonclient
import feedcore/http

const
  ServiceName = "FeedDaemon"
  Title = "FeedDaemon Control"
  PollMs = 3000
  WmPolled = 0x8001 # WM_APP + 1: the poll thread has a new result
  TimerId = 1
  IdService = 101
  IdStart = 102
  IdStop = 103
  IdInstall = 104
  IdUninstall = 105
  IdApps = 106
  IdFeeds = 107
  IdRefresh = 108
  IdLog = 109
  IdFolder = 110
  IdAppsLabel = 111
  IdFeedsLabel = 112
  IdRetLabel = 113
  IdRetEdit = 114
  IdRetSave = 115
  IdTab = 116
  IdAddDaemon = 117
  IdEditDaemon = 118
  IdRemoveDaemon = 119
  IdSplit = 120
  IdDlgName = 201
  IdDlgUrl = 202
  IdDlgToken = 203
  IdDlgInsecure = 204
  RpcTimeoutMs = 6000
  TabStripH = 30 # tab strip height incl. gap; everything else sits below it
  SplitH = 10 # draggable gap between the programs list and the button row
  MinListH = 60

type
  ServiceState = enum ssMissing, ssStopped, ssStarting, ssRunning, ssStopping, ssUnknown
  Remote = object
    name, url, token: string
    insecure: bool
  PollArg = object
    refreshApp: string
    remote: Remote    ## url == "" -> the local pipe daemon

var
  gMain: HWND
  gAppsH = 0 # user-chosen height of the programs list; 0 = automatic
  gDragging = false
  gFont: HFONT
  gThread: Thread[PollArg]
  gStarted = false
  gBusy: Atomic[bool]
  gLock: Lock
  gResult: string          # JSON from the poll thread, guarded by gLock
  gData = newJObject()     # last parsed result (UI thread only)
  gService = ssUnknown
  gPendingRefresh = ""
  gUpdating = false
  gSelectedApp = ""
  gRetLoaded = false       # the retention field was filled from the daemon once
  gRemotes: seq[Remote]    # external daemons; tab i+1 shows gRemotes[i], tab 0 the local daemon
  gTab = 0
  gPendingPoll = false
  gDlgDone = false
  gDlgOk = false
  gDlgHwnd: HWND

# -- Service state --------------------------------------------------------------------

proc queryService(): ServiceState =
  let scm = OpenSCManagerW(nil, nil, SC_MANAGER_CONNECT)
  if scm == 0: return ssUnknown
  defer: discard CloseServiceHandle(scm)
  let svc = OpenServiceW(scm, ServiceName, SERVICE_QUERY_STATUS)
  if svc == 0:
    return if GetLastError() == ERROR_SERVICE_DOES_NOT_EXIST: ssMissing else: ssUnknown
  defer: discard CloseServiceHandle(svc)
  var st: SERVICE_STATUS
  if QueryServiceStatus(svc, addr st) == 0: return ssUnknown
  case st.dwCurrentState
  of SERVICE_RUNNING: ssRunning
  of SERVICE_STOPPED: ssStopped
  of SERVICE_START_PENDING: ssStarting
  of SERVICE_STOP_PENDING: ssStopping
  else: ssUnknown

proc dataDir(): string =
  let d = getEnv("FEEDDAEMON_DATA")
  if d.len > 0: d else: getEnv("ProgramData", r"C:\ProgramData") / "FeedDaemon"

proc daemonExe(): string = getAppDir() / "feeddaemon.exe"

proc elevated(hwnd: HWND, exe, args: string) =
  ## Runs a hidden helper through the UAC prompt; the next poll shows the new service state.
  let r = ShellExecuteW(hwnd, "runas", exe, args, nil, SW_HIDE)
  if cast[int](r) <= 32 and cast[int](r) != SE_ERR_ACCESSDENIED: # 5 = the user declined the prompt
    discard MessageBoxW(hwnd, "Could not start: " & exe, Title, MB_OK or MB_ICONERROR)

proc doServiceAction(hwnd: HWND, id: int) =
  let sc = getEnv("SystemRoot", r"C:\Windows") / "System32" / "sc.exe"
  case id
  of IdStart: elevated(hwnd, sc, "start " & ServiceName)
  of IdStop: elevated(hwnd, sc, "stop " & ServiceName)
  of IdInstall, IdUninstall:
    if not fileExists(daemonExe()):
      discard MessageBoxW(hwnd, "feeddaemon.exe not found next to " & getAppFilename(), Title, MB_OK or MB_ICONERROR)
      return
    if id == IdInstall:
      elevated(hwnd, "cmd.exe", "/c \"\"" & daemonExe() & "\" install && \"" & sc & "\" start " & ServiceName & "\"")
    else:
      if MessageBoxW(hwnd, "Stop and remove the FeedDaemon service?", Title, MB_YESNO or MB_ICONQUESTION) == IDYES:
        elevated(hwnd, daemonExe(), "uninstall")
  else: discard

# -- Background polling ----------------------------------------------------------------

proc remoteCall(r: Remote, req: JsonNode): JsonNode {.gcsafe.} =
  ## POST <url>/rpc with the bearer token; a transport error counts as "daemon not reachable".
  var session: HttpSession
  try:
    session = openSession("FeedDaemonCtl/0.1")
    let response = httpPostJson(session, r.url.strip(chars = {'/'}, leading = false) & "/rpc",
      RpcTimeoutMs, $req, r.token, r.insecure)
    if response.statusCode == 401: return %*{"ok": false, "error": "invalid or missing token"}
    try:
      result = parseJson(response.body)
      if result.kind != JObject: result = %*{"ok": false, "error": "malformed reply"}
    except CatchableError:
      result = %*{"ok": false, "error": "HTTP " & $response.statusCode}
  except CatchableError:
    result = unreachable()
  finally:
    if session != nil: closeSession(session)

proc rpc(r: Remote, req: JsonNode): JsonNode {.gcsafe.} =
  if r.url.len > 0: remoteCall(r, req) else: daemonCall(req)

proc pollMain(arg: PollArg) {.thread.} =
  {.cast(gcsafe).}:
    let r = arg.remote
    var res = %*{"reachable": false, "key": r.url}
    let ping = rpc(r, %*{"action": "ping"})
    if ping.isOk:
      res["reachable"] = %true
      let cfg = rpc(r, %*{"action": "get_config"})
      if cfg.isOk: res["retention_days"] = cfg["retention_days"]
      if arg.refreshApp.len > 0:
        discard rpc(r, %*{"action": "refresh", "app_id": arg.refreshApp})
      let st = rpc(r, %*{"action": "status"})
      var feeds = newJObject()
      if st.isOk:
        res["apps"] = st["apps"]
        for a in st["apps"]:
          let id = a{"app_id"}.getStr()
          let lf = rpc(r, %*{"action": "list_feeds", "app_id": id})
          if lf.isOk: feeds[id] = lf["feeds"]
      res["feeds"] = feeds
    else:
      res["error"] = %ping{"error"}.getStr()
    withLock gLock:
      gResult = $res
    gBusy.store(false)
    discard PostMessageW(gMain, UINT(WmPolled), 0, 0)

proc curRemote(): Remote =
  if gTab > 0 and gTab <= gRemotes.len: gRemotes[gTab - 1] else: Remote()

proc startPoll(refreshApp = "") =
  if gBusy.exchange(true):
    gPendingPoll = true
    if refreshApp.len > 0: gPendingRefresh = refreshApp
    return
  if gStarted: joinThread(gThread)
  gStarted = true
  createThread(gThread, pollMain, PollArg(refreshApp: refreshApp, remote: curRemote()))

# -- External daemons (persisted) ------------------------------------------------------

proc remotesFile(): string = getConfigDir() / "FeedDaemon" / "feeddaemonctl.json"

proc loadRemotes() =
  gRemotes = @[]
  try:
    for d in parseFile(remotesFile()){"daemons"}.elems:
      let r = Remote(name: d{"name"}.getStr(), url: d{"url"}.getStr(), token: d{"token"}.getStr(),
                     insecure: d{"insecure"}.getBool())
      if r.url.len > 0: gRemotes.add r
  except CatchableError: discard

proc saveRemotes(hwnd: HWND) =
  var arr = newJArray()
  for r in gRemotes:
    arr.add %*{"name": r.name, "url": r.url, "token": r.token, "insecure": r.insecure}
  try:
    createDir(remotesFile().parentDir)
    writeFile(remotesFile(), pretty(%*{"daemons": arr}))
  except CatchableError as e:
    discard MessageBoxW(hwnd, "Could not save the daemon list: " & e.msg, Title, MB_OK or MB_ICONERROR)

# -- Controls --------------------------------------------------------------------------

proc ctl(id: int): HWND = GetDlgItem(gMain, int32(id))

proc makeChild(cls, text: string, id: int, style: DWORD, ex: DWORD = 0): HWND =
  result = CreateWindowExW(ex, cls, text, WS_CHILD or WS_VISIBLE or style, 0, 0, 10, 10, gMain, HMENU(id),
                           GetModuleHandleW(nil), nil)
  discard SendMessageW(result, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))

proc makeList(id: int, cols: openArray[(string, int)]): HWND =
  result = makeChild("SysListView32", "", id, LVS_REPORT or LVS_SINGLESEL or LVS_SHOWSELALWAYS or WS_TABSTOP,
                     WS_EX_CLIENTEDGE)
  discard SendMessageW(result, LVM_SETEXTENDEDLISTVIEWSTYLE, 0, LPARAM(LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER))
  for i, (name, width) in cols:
    var text = +$name
    var col = LVCOLUMNW(mask: LVCF_TEXT or LVCF_WIDTH, cx: int32(width), pszText: text)
    discard SendMessageW(result, LVM_INSERTCOLUMNW, WPARAM(i), cast[LPARAM](addr col))

proc selectedRow(list: HWND): int =
  SendMessageW(list, LVM_GETNEXTITEM, WPARAM(-1), LPARAM(LVNI_SELECTED)).int

proc setRows(list: HWND, rows: seq[seq[string]], selectRow = -1) =
  gUpdating = true
  discard SendMessageW(list, WM_SETREDRAW, 0, 0)
  discard SendMessageW(list, LVM_DELETEALLITEMS, 0, 0)
  for r, row in rows:
    for c, cell in row:
      var text = +$cell
      var item = LVITEMW(mask: LVIF_TEXT, iItem: int32(r), iSubItem: int32(c), pszText: text)
      discard SendMessageW(list, if c == 0: LVM_INSERTITEMW else: LVM_SETITEMW, 0, cast[LPARAM](addr item))
  if selectRow in 0 ..< rows.len:
    var item = LVITEMW(mask: LVIF_STATE, state: LVIS_SELECTED or LVIS_FOCUSED, stateMask: LVIS_SELECTED or LVIS_FOCUSED)
    discard SendMessageW(list, LVM_SETITEMSTATE, WPARAM(selectRow), cast[LPARAM](addr item))
  discard SendMessageW(list, WM_SETREDRAW, 1, 0)
  discard InvalidateRect(list, nil, TRUE)
  gUpdating = false

proc elems(n: JsonNode): seq[JsonNode] =
  ## `{}` yields nil for a missing key and iterating nil crashes
  if n != nil and n.kind == JArray: n.elems else: @[]

proc localTime(iso: string): string =
  if iso.len == 0: return "-"
  try: iso.parse("yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).local.format("yyyy-MM-dd HH:mm:ss")
  except CatchableError: iso

proc fillFeeds() =
  var rows: seq[seq[string]]
  for f in elems(gData{"feeds"}{gSelectedApp}):
    let status =
      if f{"disabled"}.getBool(): "disabled"
      elif f{"consecutive_errors"}.getInt() > 0: "errors"
      else: "ok"
    rows.add @[f{"name"}.getStr(), f{"url"}.getStr(), localTime(f{"last_fetch"}.getStr()),
               $f{"articles"}.getInt(), (if f.hasKey("http_status"): $f["http_status"].getInt() else: "-"),
               $f{"consecutive_errors"}.getInt(), status]
  setRows(ctl(IdFeeds), rows)
  SetWindowTextW(ctl(IdFeedsLabel), if gSelectedApp.len > 0: "Feeds of " & gSelectedApp else: "Feeds")

proc serviceText(): string =
  let reachable = gData{"reachable"}.getBool()
  if gTab > 0:
    let r = curRemote()
    return "External daemon " & r.url & (
      if reachable: " - reachable"
      elif gData{"error"}.getStr().len > 0: " - " & gData{"error"}.getStr()
      else: " - connecting...")
  case gService
  of ssMissing: "Service not installed" & (if reachable: " - a daemon answers on the pipe (console mode?)" else: "")
  of ssStopped: "Service installed, stopped"
  of ssStarting: "Service starting..."
  of ssRunning:
    if reachable: "Service running, daemon answers"
    else: "Service running, but the pipe does not answer"
  of ssStopping: "Service stopping..."
  of ssUnknown: "Service state unknown" & (if reachable: " - daemon answers on the pipe" else: "")

proc updateButtons() =
  proc enable(id: int, on: bool) = discard EnableWindow(ctl(id), if on: TRUE else: FALSE)
  proc show(id: int, on: bool) = discard ShowWindow(ctl(id), if on: SW_SHOW else: SW_HIDE)
  let local = gTab == 0
  for id in [IdStart, IdStop, IdInstall, IdUninstall, IdLog, IdFolder]: show(id, local)
  for id in [IdEditDaemon, IdRemoveDaemon]: show(id, not local)
  enable(IdStart, gService == ssStopped)
  enable(IdStop, gService in {ssRunning, ssStarting})
  enable(IdInstall, gService == ssMissing)
  enable(IdUninstall, gService in {ssStopped, ssRunning})
  enable(IdRefresh, gSelectedApp.len > 0 and gData{"reachable"}.getBool())
  enable(IdRetEdit, local and gData{"reachable"}.getBool()) # a token cannot change the daemon's config
  enable(IdRetSave, local and gData{"reachable"}.getBool())
  SetWindowTextW(ctl(IdService), serviceText())

proc applyResult() =
  var raw: string
  withLock gLock:
    raw = gResult
  try: gData = parseJson(raw)
  except CatchableError: return
  if gData{"key"}.getStr() != curRemote().url:   # the tab changed while polling
    gData = newJObject()
    startPoll()
    return
  if not gRetLoaded and gData.hasKey("retention_days"):
    gRetLoaded = true
    SetWindowTextW(ctl(IdRetEdit), $gData["retention_days"].getInt())
  var rows: seq[seq[string]]
  var sel = -1
  var first = ""
  for a in elems(gData{"apps"}):
    let id = a{"app_id"}.getStr()
    if first.len == 0: first = id
    if id == gSelectedApp: sel = rows.len
    rows.add @[id, (if a{"authorized"}.getBool(): "yes" else: "waiting for register"),
               (if a{"running"}.getBool(): "fetching" else: a{"last_status"}.getStr()),
               localTime(a{"last_run"}.getStr()), $a{"last_new"}.getInt(), $a{"feeds"}.getInt(),
               $a{"delivered_up_to"}.getBiggestInt(), $a{"acked_up_to"}.getBiggestInt(), $a{"unacked"}.getBiggestInt(),
               a{"work_dir"}.getStr()]
  if sel < 0 and first.len > 0:
    gSelectedApp = first
    sel = 0
  elif first.len == 0: gSelectedApp = ""
  setRows(ctl(IdApps), rows, sel)
  fillFeeds()
  updateButtons()
  if gPendingRefresh.len > 0 or gPendingPoll:
    let app = gPendingRefresh
    gPendingRefresh = ""
    gPendingPoll = false
    startPoll(app)

var gSplitApps = 0 # actual programs-list height of the last layout

proc layout(w, h: int) =
  let m = 10
  let bw = 110
  let t = TabStripH
  # one batched move: all controls are repositioned and repainted together (no flicker)
  var dwp = BeginDeferWindowPos(24)
  var moved: seq[HWND]
  proc place(id, x, y, cw, ch: int) =
    let hw = ctl(id)
    var rc: RECT
    discard GetWindowRect(hw, addr rc)
    var tl = POINT(x: rc.left, y: rc.top)
    discard ScreenToClient(gMain, addr tl)
    if tl.x == int32(x) and tl.y == int32(y) and rc.right - rc.left == int32(cw) and rc.bottom - rc.top == int32(ch):
      return # unchanged: skip, so it is not repainted
    moved.add hw
    dwp = DeferWindowPos(dwp, hw, 0, int32(x), int32(y), int32(cw), int32(ch), SWP_NOZORDER or SWP_NOACTIVATE or SWP_NOCOPYBITS)
  place(IdTab, m, m, w - 2 * m - 90, 26)
  place(IdAddDaemon, w - m - 84, m, 84, 26)
  place(IdService, m, m + t + 4, w - 4 * (bw + 6) - 2 * m, 22)
  for i, id in [IdStart, IdStop, IdInstall, IdUninstall]:
    place(id, w - m - (4 - i) * (bw + 6) + 6, m + t, bw, 26)
  place(IdEditDaemon, w - m - 2 * (bw + 6) + 6, m + t, bw, 26)
  place(IdRemoveDaemon, w - m - (bw + 6) + 6, m + t, bw, 26)
  let avail = h - 2 * m - 26 - 22 - 22 - 32 - 8 - t
  let maxApps = max(h - m - 126 - t - SplitH + 8 - 60, MinListH)
  let appsH = if gAppsH > 0: clamp(gAppsH, MinListH, maxApps) else: max(avail div 3, 60)
  place(IdAppsLabel, m, 44 + t, w - 2 * m, 18)
  place(IdApps, m, 64 + t, w - 2 * m, appsH)
  gSplitApps = appsH
  let by = 64 + t + appsH + SplitH
  place(IdSplit, m, 64 + t + appsH + SplitH div 2 - 1, w - 2 * m, 2)
  place(IdRefresh, m, by, 150, 26)
  place(IdLog, m + 156, by, 110, 26)
  place(IdFolder, m + 272, by, 130, 26)
  place(IdRetLabel, m + 420, by + 5, 190, 18)
  place(IdRetEdit, m + 614, by + 2, 50, 22)
  place(IdRetSave, m + 670, by, 70, 26)
  place(IdFeedsLabel, m, by + 34, w - 2 * m, 18)
  place(IdFeeds, m, by + 54, w - 2 * m, max(h - (by + 54) - m, 40))
  if dwp != 0: discard EndDeferWindowPos(dwp)
  for hw in moved: # repaint every moved control completely (no stale pixels, no vanished buttons)
    discard RedrawWindow(hw, nil, 0, RDW_INVALIDATE or RDW_ALLCHILDREN)

proc onSplitter(y: int): bool =
  let top = 64 + TabStripH + gSplitApps
  y >= top and y < top + SplitH

proc openPath(p: string) = discard ShellExecuteW(gMain, "open", p, nil, nil, SW_SHOWNORMAL)

proc saveRetention(hwnd: HWND) =
  var buf: array[16, WCHAR]
  discard GetWindowTextW(ctl(IdRetEdit), addr buf[0], 16)
  var days = 0
  try: days = parseInt($cast[WideCString](addr buf[0]))
  except ValueError: discard
  if days < 1 or days > 60:
    discard MessageBoxW(hwnd, "Please enter a number of days between 1 and 60.", Title, MB_OK or MB_ICONWARNING)
    return
  let r = daemonCall(%*{"action": "set_config", "retention_days": days})
  if r.isOk:
    SetWindowTextW(ctl(IdRetEdit), $r{"retention_days"}.getInt(days))
  else:
    discard MessageBoxW(hwnd, "Could not save: " & r{"error"}.getStr("daemon not reachable"), Title, MB_OK or MB_ICONERROR)

proc windowText(h: HWND): string =
  let n = int(GetWindowTextLengthW(h))
  if n == 0: return ""
  var buf = newSeq[WCHAR](n + 1)
  discard GetWindowTextW(h, addr buf[0], int32(n + 1))
  $cast[WideCString](addr buf[0])

var gDlgResult: Remote

proc dlgProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  {.cast(gcsafe).}:
    case msg
    of WM_COMMAND:
      case int(LOWORD(wParam))
      of IDOK:
        let r = Remote(name: windowText(GetDlgItem(hwnd, int32(IdDlgName))).strip(),
                       url: windowText(GetDlgItem(hwnd, int32(IdDlgUrl))).strip(),
                       token: windowText(GetDlgItem(hwnd, int32(IdDlgToken))).strip(),
                       insecure: SendMessageW(GetDlgItem(hwnd, int32(IdDlgInsecure)), BM_GETCHECK, 0, 0) == BST_CHECKED)
        if not (r.url.toLowerAscii.startsWith("http://") or r.url.toLowerAscii.startsWith("https://")):
          discard MessageBoxW(hwnd, "The URL must start with http:// or https://", Title, MB_OK or MB_ICONWARNING)
        elif r.token.len == 0:
          discard MessageBoxW(hwnd, "Please enter the token of the external daemon.", Title, MB_OK or MB_ICONWARNING)
        else:
          gDlgResult = r
          if gDlgResult.name.len == 0: gDlgResult.name = r.url.split("://")[^1].split('/')[0]
          gDlgOk = true
          gDlgDone = true
      of IDCANCEL: gDlgDone = true
      else: discard
      return 0
    of WM_CLOSE:
      gDlgDone = true
      return 0
    else: discard
    DefWindowProcW(hwnd, msg, wParam, lParam)

proc editDaemon(owner: HWND, initial: Remote, caption: string): bool =
  ## Modal dialog: name, URL, token, "accept untrusted certificate". The result lands in gDlgResult.
  let inst = GetModuleHandleW(nil)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = dlgProc
  wc.hInstance = inst
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  wc.lpszClassName = "FeedDaemonCtlDlg"
  discard RegisterClassExW(addr wc) # fails harmlessly when registered by an earlier call
  var rc = RECT(left: 0, top: 0, right: 470, bottom: 190)
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  discard AdjustWindowRect(addr rc, style, FALSE)
  let dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, "FeedDaemonCtlDlg", caption, style, CW_USEDEFAULT, CW_USEDEFAULT,
                            rc.right - rc.left, rc.bottom - rc.top, owner, 0, inst, nil)
  if dlg == 0: return false
  proc child(cls, text: string, id: int, style: DWORD, x, y, w, h: int, ex: DWORD = 0): HWND =
    result = CreateWindowExW(ex, cls, text, WS_CHILD or WS_VISIBLE or style, int32(x), int32(y), int32(w), int32(h),
                             dlg, HMENU(id), inst, nil)
    discard SendMessageW(result, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))
  discard child("STATIC", "Name:", 0, SS_LEFT, 12, 18, 90, 18)
  discard child("EDIT", initial.name, IdDlgName, ES_AUTOHSCROLL or WS_TABSTOP, 110, 14, 346, 22, WS_EX_CLIENTEDGE)
  discard child("STATIC", "URL (https://host:port):", 0, SS_LEFT, 12, 50, 98, 18)
  discard child("EDIT", initial.url, IdDlgUrl, ES_AUTOHSCROLL or WS_TABSTOP, 110, 46, 346, 22, WS_EX_CLIENTEDGE)
  discard child("STATIC", "Token:", 0, SS_LEFT, 12, 82, 90, 18)
  discard child("EDIT", initial.token, IdDlgToken, ES_AUTOHSCROLL or WS_TABSTOP, 110, 78, 346, 22, WS_EX_CLIENTEDGE)
  let chk = child("BUTTON", "Accept an untrusted / mismatching TLS certificate", IdDlgInsecure,
                  BS_AUTOCHECKBOX or WS_TABSTOP, 110, 110, 346, 20)
  if initial.insecure: discard SendMessageW(chk, BM_SETCHECK, BST_CHECKED, 0)
  discard child("BUTTON", "OK", IDOK, BS_DEFPUSHBUTTON or WS_TABSTOP, 290, 148, 80, 26)
  discard child("BUTTON", "Cancel", IDCANCEL, BS_PUSHBUTTON or WS_TABSTOP, 376, 148, 80, 26)
  # centre over the owner
  var orc, drc: RECT
  discard GetWindowRect(owner, addr orc)
  discard GetWindowRect(dlg, addr drc)
  discard SetWindowPos(dlg, 0, orc.left + ((orc.right - orc.left) - (drc.right - drc.left)) div 2,
                       orc.top + ((orc.bottom - orc.top) - (drc.bottom - drc.top)) div 2, 0, 0, SWP_NOSIZE or SWP_NOZORDER)
  gDlgDone = false
  gDlgOk = false
  discard EnableWindow(owner, FALSE)
  discard ShowWindow(dlg, SW_SHOW)
  discard SetFocus(GetDlgItem(dlg, int32(IdDlgName)))
  var m: MSG
  while not gDlgDone and GetMessageW(addr m, 0, 0, 0) > 0:
    if IsDialogMessageW(dlg, addr m) == 0:
      discard TranslateMessage(addr m)
      discard DispatchMessageW(addr m)
  discard EnableWindow(owner, TRUE)
  discard DestroyWindow(dlg)
  discard SetForegroundWindow(owner)
  gDlgOk

# -- Tabs ------------------------------------------------------------------------------

proc fillTabs() =
  let tab = ctl(IdTab)
  discard SendMessageW(tab, TCM_DELETEALLITEMS, 0, 0)
  proc add(i: int, name: string) =
    var text = +$name
    var item = TCITEMW(mask: TCIF_TEXT, pszText: text)
    discard SendMessageW(tab, TCM_INSERTITEMW, WPARAM(i), cast[LPARAM](addr item))
  add(0, "Local")
  for i, r in gRemotes: add(i + 1, r.name)
  discard SendMessageW(tab, TCM_SETCURSEL, WPARAM(gTab), 0)

proc switchTab(n: int) =
  ## Shows another daemon: forget what the previous one reported and poll the new one right away.
  gTab = clamp(n, 0, gRemotes.len)
  gData = newJObject()
  gSelectedApp = ""
  gRetLoaded = false
  SetWindowTextW(ctl(IdRetEdit), "")
  setRows(ctl(IdApps), @[])
  fillFeeds()
  updateButtons()
  startPoll()

proc onCreate(hwnd: HWND) =
  gMain = hwnd
  gFont = cast[HFONT](GetStockObject(DEFAULT_GUI_FONT))
  discard makeChild("SysTabControl32", "", IdTab, WS_TABSTOP)
  discard makeChild("BUTTON", "Add daemon...", IdAddDaemon, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Edit...", IdEditDaemon, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Remove", IdRemoveDaemon, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("STATIC", "", IdService, SS_LEFT or SS_ENDELLIPSIS)
  discard makeChild("BUTTON", "Start", IdStart, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Stop", IdStop, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Install", IdInstall, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Uninstall", IdUninstall, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("STATIC", "Registered programs", IdAppsLabel, SS_LEFT)
  discard makeList(IdApps, [("Program", 110), ("Authorized", 120), ("Status", 120), ("Last run", 130), ("New", 45),
                            ("Feeds", 50), ("Delivered", 75), ("Acked", 65), ("Open", 55), ("Folder", 260)])
  discard makeChild("BUTTON", "Refresh now", IdRefresh, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Open log", IdLog, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("BUTTON", "Open data folder", IdFolder, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("STATIC", "", IdSplit, 0x10) # SS_ETCHEDHORZ: the visible divider line
  discard makeChild("STATIC", "Keep headlines for (days, 1-60):", IdRetLabel, SS_RIGHT)
  discard makeChild("EDIT", "", IdRetEdit, ES_NUMBER or ES_AUTOHSCROLL or WS_TABSTOP, WS_EX_CLIENTEDGE)
  discard SendMessageW(ctl(IdRetEdit), EM_SETLIMITTEXT, 2, 0)
  discard makeChild("BUTTON", "Save", IdRetSave, BS_PUSHBUTTON or WS_TABSTOP)
  discard makeChild("STATIC", "Feeds", IdFeedsLabel, SS_LEFT)
  discard makeList(IdFeeds, [("Name", 160), ("URL", 330), ("Last fetch", 130), ("Articles", 60), ("HTTP", 50),
                             ("Errors", 50), ("Status", 70)])
  fillTabs()
  gService = queryService()
  updateButtons()
  startPoll()
  discard SetTimer(hwnd, TimerId, PollMs, nil)

proc wndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  {.cast(gcsafe).}:
    case msg
    of WM_CREATE:
      onCreate(hwnd)
      return 0
    of WM_SIZE:
      layout(int(LOWORD(lParam)), int(HIWORD(lParam)))
      return 0
    of WM_SETCURSOR:
      var pt: POINT
      discard GetCursorPos(addr pt)
      discard ScreenToClient(hwnd, addr pt)
      if gDragging or onSplitter(int(pt.y)):
        discard SetCursor(LoadCursorW(0, IDC_SIZENS))
        return TRUE
    of WM_LBUTTONDOWN:
      if onSplitter(int(cast[int16](HIWORD(lParam)))):
        gDragging = true
        discard SetCapture(hwnd)
      return 0
    of WM_MOUSEMOVE:
      if gDragging:
        var rc: RECT
        discard GetClientRect(hwnd, addr rc)
        gAppsH = max(int(cast[int16](HIWORD(lParam))) - (64 + TabStripH) - SplitH div 2, MinListH)
        layout(int(rc.right), int(rc.bottom))
        gAppsH = gSplitApps # keep the clamped value
      return 0
    of WM_LBUTTONUP:
      if gDragging:
        gDragging = false
        discard ReleaseCapture()
      return 0
    of WM_GETMINMAXINFO:
      let mmi = cast[ptr MINMAXINFO](lParam)
      mmi.ptMinTrackSize = POINT(x: 640, y: 420)
      return 0
    of WM_TIMER:
      gService = queryService()
      updateButtons()
      startPoll()
      return 0
    of UINT(WmPolled):
      gService = queryService()
      applyResult()
      return 0
    of WM_COMMAND:
      let id = int(LOWORD(wParam))
      case id
      of IdStart, IdStop, IdInstall, IdUninstall:
        doServiceAction(hwnd, id)
        # elevated helpers finish asynchronously: look again a little later
        discard SetTimer(hwnd, TimerId, 1000, nil)
      of IdRefresh:
        if gSelectedApp.len > 0: startPoll(gSelectedApp)
      of IdLog: openPath(dataDir() / "feeddaemon.log")
      of IdFolder: openPath(dataDir())
      of IdRetSave: saveRetention(hwnd)
      of IdAddDaemon:
        if editDaemon(hwnd, Remote(), "Add external daemon"):
          gRemotes.add gDlgResult
          saveRemotes(hwnd)
          fillTabs()
          switchTab(gRemotes.len)
          fillTabs()
      of IdEditDaemon:
        if gTab > 0 and editDaemon(hwnd, curRemote(), "Edit external daemon"):
          gRemotes[gTab - 1] = gDlgResult
          saveRemotes(hwnd)
          fillTabs()
          switchTab(gTab)
      of IdRemoveDaemon:
        if gTab > 0 and MessageBoxW(hwnd, "Remove the external daemon \"" & curRemote().name & "\" from this list?",
                                    Title, MB_YESNO or MB_ICONQUESTION) == IDYES:
          gRemotes.delete(gTab - 1)
          saveRemotes(hwnd)
          gTab -= 1
          fillTabs()
          switchTab(gTab)
      else: discard
      return 0
    of WM_NOTIFY:
      let nm = cast[ptr NMLISTVIEW](lParam)
      if int(nm.hdr.idFrom) == IdTab and int(cast[int32](nm.hdr.code)) == int(TCN_SELCHANGE):
        let sel = int(SendMessageW(ctl(IdTab), TCM_GETCURSEL, 0, 0))
        if sel >= 0 and sel != gTab: switchTab(sel)
        return 0
      if not gUpdating and int(nm.hdr.idFrom) == IdApps and int(cast[int32](nm.hdr.code)) == int(LVN_ITEMCHANGED) and
         (nm.uNewState and LVIS_SELECTED) != 0:
        let row = selectedRow(ctl(IdApps))
        if row >= 0:
          let apps = gData{"apps"}
          if apps != nil and apps.kind == JArray and row < apps.len:
            gSelectedApp = apps[row]{"app_id"}.getStr()
            fillFeeds()
            updateButtons()
      return 0
    of WM_DESTROY:
      discard KillTimer(hwnd, TimerId)
      PostQuitMessage(0)
      return 0
    else: discard
    DefWindowProcW(hwnd, msg, wParam, lParam)

proc main() =
  initLock(gLock)
  loadRemotes()
  var icc = TINITCOMMONCONTROLSEX(dwSize: DWORD(sizeof(TINITCOMMONCONTROLSEX)), dwICC: ICC_LISTVIEW_CLASSES or ICC_TAB_CLASSES)
  discard InitCommonControlsEx(addr icc)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = wndProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hIcon = LoadIconW(0, IDI_APPLICATION)
  wc.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  wc.lpszClassName = "FeedDaemonCtl"
  if RegisterClassExW(addr wc) == 0: quit(1)
  let hwnd = CreateWindowExW(WS_EX_COMPOSITED, "FeedDaemonCtl", Title, WS_OVERLAPPEDWINDOW or WS_CLIPCHILDREN or WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT,
                             900, 560, 0, 0, wc.hInstance, nil)
  if hwnd == 0: quit(1)
  var m: MSG
  while GetMessageW(addr m, 0, 0, 0) > 0:
    if IsDialogMessageW(hwnd, addr m) == 0:
      discard TranslateMessage(addr m)
      discard DispatchMessageW(addr m)

main()
