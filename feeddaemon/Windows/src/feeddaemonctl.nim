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
## change the daemon's config, so an external tab lists that one program (all of them with a monitor token, `feeddaemon
## token create --all`) and has a read-only retention field.
import std/[json, os, times, locks, atomics, strutils, uri, tables, algorithm, parseutils]
import winim/lean
import winim/inc/[commctrl, winsvc, shellapi]
import daemonclient, feedpair
import feedcore/[http, feedcheck]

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
  IdMenuCopy = 301       # feed row context menu
  IdMenuCheck = 302
  WmChecked = 0x8002     # WM_APP + 2: a feed check finished (lParam: ptr string, owned by the receiver)
  CheckTimeoutMs = 10_000
  IdDlgName = 201
  IdDlgUrl = 202
  IdDlgToken = 203
  IdDlgInsecure = 204
  IdDlgPair = 205        # "Request access...": asks the daemon for a monitor token, allowed on the server
  IdDlgPairStatus = 206
  PairTimerId = 2
  PairPollMs = 2000
  RpcTimeoutMs = 6000
  DefaultRemotePort = "8765" # the Linux feeddaemon's default HTTP port
  TabStripHeight = 30 # tab strip height incl. gap; everything else sits below it
  SplitterHeight = 10 # draggable gap between the programs list and the button row
  MinListHeight = 60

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
  gAppsListHeight = 0 # user-chosen height of the programs list; 0 = automatic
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
  gSortColumn = [-1, -1]       # per list (0 = programs, 1 = feeds): sorted column, -1 = server order
  gSortAscending = [true, true]

# -- Service state --------------------------------------------------------------------

proc queryService(): ServiceState =
  let serviceManager = OpenSCManagerW(nil, nil, SC_MANAGER_CONNECT)
  if serviceManager == 0: return ssUnknown
  defer: discard CloseServiceHandle(serviceManager)
  let serviceHandle = OpenServiceW(serviceManager, ServiceName, SERVICE_QUERY_STATUS)
  if serviceHandle == 0:
    return if GetLastError() == ERROR_SERVICE_DOES_NOT_EXIST: ssMissing else: ssUnknown
  defer: discard CloseServiceHandle(serviceHandle)
  var serviceStatus: SERVICE_STATUS
  if QueryServiceStatus(serviceHandle, addr serviceStatus) == 0: return ssUnknown
  case serviceStatus.dwCurrentState
  of SERVICE_RUNNING: ssRunning
  of SERVICE_STOPPED: ssStopped
  of SERVICE_START_PENDING: ssStarting
  of SERVICE_STOP_PENDING: ssStopping
  else: ssUnknown

proc dataDir(): string =
  let overrideDir = getEnv("FEEDDAEMON_DATA")
  if overrideDir.len > 0: overrideDir else: getEnv("ProgramData", r"C:\ProgramData") / "FeedDaemon"

proc daemonExe(): string = getAppDir() / "feeddaemon.exe"

proc elevated(hwnd: HWND, exe, args: string) =
  ## Runs a hidden helper through the UAC prompt; the next poll shows the new service state.
  let shellResult = ShellExecuteW(hwnd, "runas", exe, args, nil, SW_HIDE)
  if cast[int](shellResult) <= 32 and cast[int](shellResult) != SE_ERR_ACCESSDENIED: # 5 = the user declined the prompt
    discard MessageBoxW(hwnd, "Could not start: " & exe, Title, MB_OK or MB_ICONERROR)

proc doServiceAction(hwnd: HWND, id: int) =
  let scExePath = getEnv("SystemRoot", r"C:\Windows") / "System32" / "sc.exe"
  case id
  of IdStart: elevated(hwnd, scExePath, "start " & ServiceName)
  of IdStop: elevated(hwnd, scExePath, "stop " & ServiceName)
  of IdInstall, IdUninstall:
    if not fileExists(daemonExe()):
      discard MessageBoxW(hwnd, "feeddaemon.exe not found next to " & getAppFilename(), Title, MB_OK or MB_ICONERROR)
      return
    if id == IdInstall:
      elevated(hwnd, "cmd.exe", "/c \"\"" & daemonExe() & "\" install && \"" & scExePath & "\" start " & ServiceName & "\"")
    else:
      if MessageBoxW(hwnd, "Stop and remove the FeedDaemon service?", Title, MB_YESNO or MB_ICONQUESTION) == IDYES:
        elevated(hwnd, daemonExe(), "uninstall")
  else: discard

# -- Background polling ----------------------------------------------------------------

proc remoteCall(remote: Remote, req: JsonNode, timeoutMs = RpcTimeoutMs): JsonNode {.gcsafe.} =
  ## POST <url>/rpc with the bearer token; a transport error counts as "daemon not reachable".
  var session: HttpSession
  try:
    session = openSession("FeedDaemonCtl/0.1")
    let response = httpPostJson(session, remote.url.strip(chars = {'/'}, leading = false) & "/rpc",
      timeoutMs, $req, remote.token, remote.insecure)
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

proc rpc(remote: Remote, req: JsonNode): JsonNode {.gcsafe.} =
  if remote.url.len > 0: remoteCall(remote, req) else: daemonCall(req)

proc pollMain(arg: PollArg) {.thread.} =
  {.cast(gcsafe).}:
    let remote = arg.remote
    var pollResult = %*{"reachable": false, "key": remote.url}
    let ping = rpc(remote, %*{"action": "ping"})
    if ping.isOk:
      pollResult["reachable"] = %true
      let config = rpc(remote, %*{"action": "get_config"})
      if config.isOk: pollResult["retention_days"] = config["retention_days"]
      if arg.refreshApp.len > 0:
        discard rpc(remote, %*{"action": "refresh", "app_id": arg.refreshApp})
      let statusReply = rpc(remote, %*{"action": "status"})
      var feedsByApp = newJObject()
      if statusReply.isOk:
        pollResult["apps"] = statusReply["apps"]
        for appJson in statusReply["apps"]:
          let appId = appJson{"app_id"}.getStr()
          let feedsReply = rpc(remote, %*{"action": "list_feeds", "app_id": appId})
          if feedsReply.isOk: feedsByApp[appId] = feedsReply["feeds"]
      pollResult["feeds"] = feedsByApp
    else:
      pollResult["error"] = %ping{"error"}.getStr()
    withLock gLock:
      gResult = $pollResult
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
    let configJson = parseFile(remotesFile())
    for daemonJson in configJson{"daemons"}.elems:
      let remote = Remote(name: daemonJson{"name"}.getStr(), url: daemonJson{"url"}.getStr(), token: daemonJson{"token"}.getStr(),
                     insecure: daemonJson{"insecure"}.getBool())
      if remote.url.len > 0: gRemotes.add remote
    let lastTabUrl = configJson{"last_tab"}.getStr()   # "" = Local
    for remoteIndex, remote in gRemotes:
      if remote.url == lastTabUrl: gTab = remoteIndex + 1
    for listIndex, key in ["apps", "feeds"]:
      let sortJson = configJson{"sort", key}
      if sortJson != nil and sortJson.kind == JArray and sortJson.len == 2:
        gSortColumn[listIndex] = sortJson[0].getInt(-1)
        gSortAscending[listIndex] = sortJson[1].getBool(true)
  except CatchableError: discard

proc saveRemotes(hwnd: HWND) =
  var daemonsJson = newJArray()
  for remote in gRemotes:
    daemonsJson.add %*{"name": remote.name, "url": remote.url, "token": remote.token, "insecure": remote.insecure}
  try:
    createDir(remotesFile().parentDir)
    writeFile(remotesFile(), pretty(%*{"daemons": daemonsJson, "last_tab": curRemote().url,
      "sort": {"apps": [gSortColumn[0], gSortAscending[0]], "feeds": [gSortColumn[1], gSortAscending[1]]}}))
  except CatchableError as failure:
    discard MessageBoxW(hwnd, "Could not save the daemon list: " & failure.msg, Title, MB_OK or MB_ICONERROR)

# -- Controls --------------------------------------------------------------------------

proc ctl(id: int): HWND = GetDlgItem(gMain, int32(id))

proc makeChild(className, text: string, id: int, style: DWORD, extendedStyle: DWORD = 0): HWND =
  result = CreateWindowExW(extendedStyle, className, text, WS_CHILD or WS_VISIBLE or style, 0, 0, 10, 10, gMain, HMENU(id),
                           GetModuleHandleW(nil), nil)
  discard SendMessageW(result, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))

var gColumnNames: Table[HWND, seq[string]]

proc updateArrows(list: HWND, listIndex: int) =
  ## Header text only (LVCF_TEXT): works without visual styles, unlike HDF_SORTUP
  for columnIndex, name in gColumnNames.getOrDefault(list):
    let arrow = if columnIndex != gSortColumn[listIndex]: "" elif gSortAscending[listIndex]: " ▲" else: " ▼"
    var text = +$(name & arrow)
    var column = LVCOLUMNW(mask: LVCF_TEXT, pszText: text)
    discard SendMessageW(list, LVM_SETCOLUMNW, WPARAM(columnIndex), cast[LPARAM](addr column))

proc makeList(id: int, cols: openArray[(string, int)]): HWND =
  result = makeChild("SysListView32", "", id, LVS_REPORT or LVS_SINGLESEL or LVS_SHOWSELALWAYS or WS_TABSTOP,
                     WS_EX_CLIENTEDGE)
  discard SendMessageW(result, LVM_SETEXTENDEDLISTVIEWSTYLE, 0, LPARAM(LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER))
  for columnIndex, (name, width) in cols:
    var text = +$name
    var column = LVCOLUMNW(mask: LVCF_TEXT or LVCF_WIDTH, cx: int32(width), pszText: text)
    discard SendMessageW(result, LVM_INSERTCOLUMNW, WPARAM(columnIndex), cast[LPARAM](addr column))
    gColumnNames.mgetOrPut(result, @[]).add name
  updateArrows(result, if id == IdApps: 0 else: 1)

proc selectedRow(list: HWND): int =
  SendMessageW(list, LVM_GETNEXTITEM, WPARAM(-1), LPARAM(LVNI_SELECTED)).int

proc windowText(window: HWND): string =
  let textLength = int(GetWindowTextLengthW(window))
  if textLength == 0: return ""
  var textBuffer = newSeq[WCHAR](textLength + 1)
  discard GetWindowTextW(window, addr textBuffer[0], int32(textLength + 1))
  $cast[WideCString](addr textBuffer[0])

var gShownRows: Table[HWND, seq[seq[string]]] # what each list currently displays

proc setRows(list: HWND, rows: seq[seq[string]], selectRow = -1) =
  ## Touches only the cells that changed: a full rebuild every poll flickered and reset the scroll position.
  gUpdating = true
  var shown = gShownRows.getOrDefault(list)
  while shown.len > rows.len:
    discard SendMessageW(list, LVM_DELETEITEM, WPARAM(shown.len - 1), 0)
    shown.setLen(shown.len - 1)
  for rowIndex, row in rows:
    let isNew = rowIndex >= shown.len
    for columnIndex, cell in row:
      if not isNew and columnIndex < shown[rowIndex].len and shown[rowIndex][columnIndex] == cell: continue
      var text = +$cell
      var item = LVITEMW(mask: LVIF_TEXT, iItem: int32(rowIndex), iSubItem: int32(columnIndex), pszText: text)
      discard SendMessageW(list, if isNew and columnIndex == 0: LVM_INSERTITEMW else: LVM_SETITEMW, 0, cast[LPARAM](addr item))
  gShownRows[list] = rows
  if selectRow in 0 ..< rows.len and selectedRow(list) != selectRow:
    var item = LVITEMW(mask: LVIF_STATE, state: LVIS_SELECTED or LVIS_FOCUSED, stateMask: LVIS_SELECTED or LVIS_FOCUSED)
    discard SendMessageW(list, LVM_SETITEMSTATE, WPARAM(selectRow), cast[LPARAM](addr item))
  gUpdating = false

proc setText(control: HWND, text: string) =
  ## SetWindowText repaints even when the text is unchanged.
  if windowText(control) != text: SetWindowTextW(control, text)

proc elems(node: JsonNode): seq[JsonNode] =
  ## `{}` yields nil for a missing key and iterating nil crashes
  if node != nil and node.kind == JArray: node.elems else: @[]

proc localTime(iso: string): string =
  if iso.len == 0: return "-"
  try: iso.parse("yyyy-MM-dd'T'HH:mm:ss'Z'", utc()).local.format("yyyy-MM-dd HH:mm:ss")
  except CatchableError: iso

proc sortRows(rows: var seq[seq[string]], listIndex: int) =
  ## Numbers compare as numbers ("10" after "9"), everything else case-insensitive; the sort is stable.
  let column = gSortColumn[listIndex]
  if column < 0: return
  let direction = if gSortAscending[listIndex]: 1 else: -1
  proc compareRows(a, b: seq[string]): int =
    if column >= a.len or column >= b.len: return 0
    var numberA, numberB: int
    let order =
      if a[column].len > 0 and parseSaturatedNatural(a[column], numberA) == a[column].len and
         b[column].len > 0 and parseSaturatedNatural(b[column], numberB) == b[column].len: cmp(numberA, numberB)
      else: cmpIgnoreCase(a[column], b[column])
    order * direction
  rows.sort(compareRows)

proc fillFeeds() =
  var rows: seq[seq[string]]
  for feedJson in elems(gData{"feeds"}{gSelectedApp}):
    let status =
      if feedJson{"disabled"}.getBool(): "disabled"
      elif feedJson{"consecutive_errors"}.getInt() > 0: "errors"
      else: "ok"
    rows.add @[feedJson{"name"}.getStr(), feedJson{"url"}.getStr(), localTime(feedJson{"last_fetch"}.getStr()),
               $feedJson{"articles"}.getInt(), (if feedJson.hasKey("http_status"): $feedJson["http_status"].getInt() else: "-"),
               $feedJson{"consecutive_errors"}.getInt(), status]
  sortRows(rows, 1)
  setRows(ctl(IdFeeds), rows)
  setText(ctl(IdFeedsLabel), if gSelectedApp.len > 0: "Feeds of " & gSelectedApp else: "Feeds")

proc serviceText(): string =
  let reachable = gData{"reachable"}.getBool()
  if gTab > 0:
    let remote = curRemote()
    return "External daemon " & remote.url & (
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
  proc enable(id: int, enabled: bool) = discard EnableWindow(ctl(id), if enabled: TRUE else: FALSE)
  proc show(id: int, enabled: bool) = discard ShowWindow(ctl(id), if enabled: SW_SHOW else: SW_HIDE)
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
  setText(ctl(IdService), serviceText())

proc fillApps() =
  var rows: seq[seq[string]]
  for appJson in elems(gData{"apps"}):
    rows.add @[appJson{"app_id"}.getStr(), (if appJson{"authorized"}.getBool(true): "yes" else: "waiting for register"),
               (if appJson{"running"}.getBool(): "fetching" else: appJson{"last_status"}.getStr()),
               localTime(appJson{"last_run"}.getStr()), $appJson{"last_new"}.getInt(), $appJson{"feeds"}.getInt(),
               $appJson{"delivered_up_to"}.getBiggestInt(), $appJson{"acked_up_to"}.getBiggestInt(), $appJson{"unacked"}.getBiggestInt(),
               appJson{"work_dir"}.getStr()]
  sortRows(rows, 0)
  var selectedIndex = -1
  for rowIndex, row in rows:
    if row[0] == gSelectedApp: selectedIndex = rowIndex
  if selectedIndex < 0 and rows.len > 0:
    gSelectedApp = rows[0][0]
    selectedIndex = 0
  elif rows.len == 0: gSelectedApp = ""
  setRows(ctl(IdApps), rows, selectedIndex)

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
  fillApps()
  fillFeeds()
  updateButtons()
  if gPendingRefresh.len > 0 or gPendingPoll:
    let app = gPendingRefresh
    gPendingRefresh = ""
    gPendingPoll = false
    startPoll(app)

var gSplitApps = 0 # actual programs-list height of the last layout

proc layout(width, height: int) =
  let margin = 10
  let buttonWidth = 110
  let tabOffset = TabStripHeight
  # one batched move: all controls are repositioned and repainted together (no flicker)
  var deferredPositions = BeginDeferWindowPos(24)
  var moved: seq[HWND]
  proc place(controlId, x, y, controlWidth, controlHeight: int) =
    let controlHandle = ctl(controlId)
    var windowRect: RECT
    discard GetWindowRect(controlHandle, addr windowRect)
    var topLeft = POINT(x: windowRect.left, y: windowRect.top)
    discard ScreenToClient(gMain, addr topLeft)
    if topLeft.x == int32(x) and topLeft.y == int32(y) and windowRect.right - windowRect.left == int32(controlWidth) and windowRect.bottom - windowRect.top == int32(controlHeight):
      return # unchanged: skip, so it is not repainted
    moved.add controlHandle
    deferredPositions = DeferWindowPos(deferredPositions, controlHandle, 0, int32(x), int32(y), int32(controlWidth), int32(controlHeight), SWP_NOZORDER or SWP_NOACTIVATE or SWP_NOCOPYBITS)
  place(IdTab, margin, margin, width - 2 * margin - 90, 26)
  place(IdAddDaemon, width - margin - 84, margin, 84, 26)
  place(IdService, margin, margin + tabOffset + 4, width - 4 * (buttonWidth + 6) - 2 * margin, 22)
  for buttonIndex, controlId in [IdStart, IdStop, IdInstall, IdUninstall]:
    place(controlId, width - margin - (4 - buttonIndex) * (buttonWidth + 6) + 6, margin + tabOffset, buttonWidth, 26)
  place(IdEditDaemon, width - margin - 2 * (buttonWidth + 6) + 6, margin + tabOffset, buttonWidth, 26)
  place(IdRemoveDaemon, width - margin - (buttonWidth + 6) + 6, margin + tabOffset, buttonWidth, 26)
  let availableHeight = height - 2 * margin - 26 - 22 - 22 - 32 - 8 - tabOffset
  let maxAppsHeight = max(height - margin - 126 - tabOffset - SplitterHeight + 8 - 60, MinListHeight)
  let appsListHeight = if gAppsListHeight > 0: clamp(gAppsListHeight, MinListHeight, maxAppsHeight) else: max(availableHeight div 3, 60)
  place(IdAppsLabel, margin, 44 + tabOffset, width - 2 * margin, 18)
  place(IdApps, margin, 64 + tabOffset, width - 2 * margin, appsListHeight)
  gSplitApps = appsListHeight
  let buttonRowY = 64 + tabOffset + appsListHeight + SplitterHeight
  place(IdSplit, margin, 64 + tabOffset + appsListHeight + SplitterHeight div 2 - 1, width - 2 * margin, 2)
  place(IdRefresh, margin, buttonRowY, 150, 26)
  place(IdLog, margin + 156, buttonRowY, 110, 26)
  place(IdFolder, margin + 272, buttonRowY, 130, 26)
  place(IdRetLabel, margin + 404, buttonRowY + 5, 206, 18)
  place(IdRetEdit, margin + 614, buttonRowY + 2, 50, 22)
  place(IdRetSave, margin + 670, buttonRowY, 70, 26)
  place(IdFeedsLabel, margin, buttonRowY + 34, width - 2 * margin, 18)
  place(IdFeeds, margin, buttonRowY + 54, width - 2 * margin, max(height - (buttonRowY + 54) - margin, 40))
  if deferredPositions != 0: discard EndDeferWindowPos(deferredPositions)
  for controlHandle in moved: # repaint every moved control completely (no stale pixels, no vanished buttons)
    discard RedrawWindow(controlHandle, nil, 0, RDW_INVALIDATE or RDW_ALLCHILDREN)

proc onSplitter(y: int): bool =
  let top = 64 + TabStripHeight + gSplitApps
  y >= top and y < top + SplitterHeight

proc openPath(path: string) = discard ShellExecuteW(gMain, "open", path, nil, nil, SW_SHOWNORMAL)

var
  gLogWnd, gLogEdit: HWND
  gLogText: string

proc refreshLog() =
  ## Shows the last 64 KB of feeddaemon.log; only touches the edit when the text changed, then scrolls to the end.
  var text = ""
  try:
    let f = open(dataDir() / "feeddaemon.log", fmRead)
    defer: f.close()
    let size = f.getFileSize()
    if size > 65536:
      f.setFilePos(size - 65536)
      text = f.readAll()
      let cut = text.find('\n')
      if cut >= 0: text = text[cut + 1 .. ^1]
    else: text = f.readAll()
  except IOError: text = "(no log yet: " & dataDir() / "feeddaemon.log" & ")"
  text = text.replace("\r\n", "\n").replace("\n", "\r\n")
  if text == gLogText: return
  gLogText = text
  SetWindowTextW(gLogEdit, text)
  discard SendMessageW(gLogEdit, EM_SETSEL, WPARAM(0x7fffffff), LPARAM(0x7fffffff))
  discard SendMessageW(gLogEdit, EM_SCROLLCARET, 0, 0)

proc logProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  {.cast(gcsafe).}:
    case msg
    of WM_SIZE:
      discard MoveWindow(gLogEdit, 0, 0, int32(LOWORD(lParam)), int32(HIWORD(lParam)), TRUE)
      return 0
    of WM_TIMER:
      refreshLog()
      return 0
    of WM_DESTROY:
      discard KillTimer(hwnd, 1)
      gLogWnd = 0
      return 0
    else: discard
    DefWindowProcW(hwnd, msg, wParam, lParam)

proc showLogWindow() =
  ## Non-modal, resizable window that follows the daemon's log every second; a second click just raises it.
  if gLogWnd != 0:
    discard SetForegroundWindow(gLogWnd)
    return
  let moduleInstance = GetModuleHandleW(nil)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.lpfnWndProc = logProc
  windowClass.hInstance = moduleInstance
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.hbrBackground = HBRUSH(COLOR_WINDOW + 1)
  windowClass.lpszClassName = "FeedDaemonCtlLog"
  discard RegisterClassExW(addr windowClass) # fails harmlessly when registered by an earlier call
  gLogWnd = CreateWindowExW(0, "FeedDaemonCtlLog", "FeedDaemon log", WS_OVERLAPPEDWINDOW or WS_CLIPCHILDREN or WS_VISIBLE,
                            CW_USEDEFAULT, CW_USEDEFAULT, 800, 500, 0, 0, moduleInstance, nil)
  if gLogWnd == 0: return
  gLogEdit = CreateWindowExW(0, "EDIT", "", WS_CHILD or WS_VISIBLE or WS_VSCROLL or WS_HSCROLL or ES_MULTILINE or ES_READONLY or ES_AUTOVSCROLL or ES_AUTOHSCROLL,
                             0, 0, 0, 0, gLogWnd, 0, moduleInstance, nil)
  discard SendMessageW(gLogEdit, WM_SETFONT, WPARAM(GetStockObject(ANSI_FIXED_FONT)), LPARAM(TRUE))
  discard SendMessageW(gLogEdit, EM_SETLIMITTEXT, 0, 0) # default limit is 32 KB
  var clientRect: RECT
  discard GetClientRect(gLogWnd, addr clientRect)
  discard MoveWindow(gLogEdit, 0, 0, clientRect.right, clientRect.bottom, TRUE)
  gLogText = ""
  refreshLog()
  discard SetTimer(gLogWnd, 1, 1000, nil)

proc copyToClipboard(text: string) =
  let wide = newWideCString(text)
  let bytes = (wide.len + 1) * 2
  if OpenClipboard(gMain) == 0: return
  discard EmptyClipboard()
  let memoryHandle = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(bytes))
  if memoryHandle != 0:
    copyMem(GlobalLock(memoryHandle), addr wide[0], bytes)
    discard GlobalUnlock(memoryHandle)
    discard SetClipboardData(CF_UNICODETEXT, memoryHandle)
  discard CloseClipboard()

# -- Feed check window ------------------------------------------------------------------

type CheckArg = object
  url: string
  window: HWND
  remote: Remote   ## url == "" -> checked from this computer
  appId: string

proc checkText(arg: CheckArg): string =
  ## Never raises. Runs on the check thread. An external daemon checks from its own host.
  const Agent = "FeedDaemonCtl/0.1"
  if arg.remote.url.len > 0:
    let reply = remoteCall(arg.remote, %*{"action": "check_feed", "app_id": arg.appId, "url": arg.url}, CheckTimeoutMs + 6000)
    if reply.isOk: return formatReport(reply["report"], "checked by the daemon " & arg.remote.name)
    let problem = reply{"error"}.getStr("unknown error")
    if "unknown action" notin problem and "not allowed" notin problem:
      return "Address:      " & arg.url & "\r\nResult:       the daemon " & arg.remote.name & " could not check it: " & problem
    # an older daemon without check_feed: better than nothing
    return formatReport(checkReport(arg.url, CheckTimeoutMs, Agent), "checked from this computer: the daemon " & arg.remote.name & " is too old for check_feed")
  formatReport(checkReport(arg.url, CheckTimeoutMs, Agent), "checked from this computer")

proc checkMain(arg: CheckArg) {.thread.} =
  {.cast(gcsafe).}:
    let reply = create(string)
    reply[] = checkText(arg)
    if PostMessageW(arg.window, UINT(WmChecked), 0, cast[LPARAM](reply)) == 0:
      reset(reply[]); dealloc(reply)   # the window was closed meanwhile

proc checkProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  {.cast(gcsafe).}:
    case msg
    of WM_SIZE:
      discard MoveWindow(GetWindow(hwnd, GW_CHILD), 0, 0, int32(LOWORD(lParam)), int32(HIWORD(lParam)), TRUE)
      return 0
    of UINT(WmChecked):
      let reply = cast[ptr string](lParam)
      SetWindowTextW(GetWindow(hwnd, GW_CHILD), reply[])
      reset(reply[]); dealloc(reply)
      return 0
    else: discard
    DefWindowProcW(hwnd, msg, wParam, lParam)

proc showCheckWindow(url: string) =
  ## One non-modal window per check; the request runs on its own thread so the UI stays responsive.
  let moduleInstance = GetModuleHandleW(nil)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.lpfnWndProc = checkProc
  windowClass.hInstance = moduleInstance
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.hbrBackground = HBRUSH(COLOR_WINDOW + 1)
  windowClass.lpszClassName = "FeedDaemonCtlCheck"
  discard RegisterClassExW(addr windowClass) # fails harmlessly when registered by an earlier call
  let window = CreateWindowExW(0, "FeedDaemonCtlCheck", "Check feed", WS_OVERLAPPEDWINDOW or WS_CLIPCHILDREN or WS_VISIBLE,
                               CW_USEDEFAULT, CW_USEDEFAULT, 640, 260, 0, 0, moduleInstance, nil)
  if window == 0: return
  let edit = CreateWindowExW(0, "EDIT", "Checking " & url & " ...", WS_CHILD or WS_VISIBLE or ES_MULTILINE or ES_READONLY or ES_AUTOVSCROLL,
                             0, 0, 0, 0, window, 0, moduleInstance, nil)
  discard SendMessageW(edit, WM_SETFONT, WPARAM(GetStockObject(ANSI_FIXED_FONT)), LPARAM(TRUE))
  var clientRect: RECT
  discard GetClientRect(window, addr clientRect)
  discard MoveWindow(edit, 0, 0, clientRect.right, clientRect.bottom, TRUE)
  let worker = create(Thread[CheckArg])   # fire and forget: never freed (a few bytes per check), must outlive this proc
  createThread(worker[], checkMain, CheckArg(url: url, window: window, remote: curRemote(), appId: gSelectedApp))

proc feedRowMenu(hwnd: HWND) =
  ## Right click on a row of the feeds list: select it, then offer "Copy feed URL" and "Check feed".
  let list = ctl(IdFeeds)
  var cursorPoint: POINT
  discard GetCursorPos(addr cursorPoint)
  var hit = LVHITTESTINFO(pt: cursorPoint)
  discard ScreenToClient(list, addr hit.pt)
  let row = int(SendMessageW(list, LVM_HITTEST, 0, cast[LPARAM](addr hit)))
  let shown = gShownRows.getOrDefault(list)
  if row < 0 or row >= shown.len: return
  var item = LVITEMW(mask: LVIF_STATE, state: LVIS_SELECTED or LVIS_FOCUSED, stateMask: LVIS_SELECTED or LVIS_FOCUSED)
  discard SendMessageW(list, LVM_SETITEMSTATE, WPARAM(row), cast[LPARAM](addr item))
  let menu = CreatePopupMenu()
  defer: discard DestroyMenu(menu)
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IdMenuCopy), "Copy feed URL")
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IdMenuCheck), "Check feed")
  let url = shown[row][1]
  case int(TrackPopupMenu(menu, TPM_RETURNCMD or TPM_RIGHTBUTTON, cursorPoint.x, cursorPoint.y, 0, hwnd, nil))
  of IdMenuCopy: copyToClipboard(url)
  of IdMenuCheck: showCheckWindow(url)
  else: discard

proc saveRetention(hwnd: HWND) =
  var textBuffer: array[16, WCHAR]
  discard GetWindowTextW(ctl(IdRetEdit), addr textBuffer[0], 16)
  var days = -1   # an empty or invalid field must not turn into 0 = keep forever
  try: days = parseInt($cast[WideCString](addr textBuffer[0]))
  except ValueError: discard
  if days < 0 or days > 3650:
    discard MessageBoxW(hwnd, "Please enter a number of days between 0 (keep forever) and 3650.", Title, MB_OK or MB_ICONWARNING)
    return
  # the daemon accepts set_config only from an elevated administrator: a hidden copy of this program sends it
  # through the UAC prompt, and the next poll shows the value that was stored
  elevated(hwnd, getAppFilename(), "--set-retention " & $days)

proc withDefaultPort(url: string): string =
  ## "https://host" -> "https://host:8765"; a URL with an explicit port stays as it is.
  var parsed = parseUri(url)
  if parsed.port.len == 0: parsed.port = DefaultRemotePort
  $parsed

var gDlgResult: Remote
var gPair: Remote          # the running access request: url / insecure it went to ("" url = none)
var gPairId: string

proc pairTransport(url, token: string, insecure: bool, req: JsonNode): JsonNode {.nimcall, gcsafe.} =
  remoteCall(Remote(url: url, token: token, insecure: insecure), req)

proc dlgUrl(hwnd: HWND): string = windowText(GetDlgItem(hwnd, int32(IdDlgUrl))).strip()
proc dlgInsecure(hwnd: HWND): bool = SendMessageW(GetDlgItem(hwnd, int32(IdDlgInsecure)), BM_GETCHECK, 0, 0) == BST_CHECKED
proc pairStatus(hwnd: HWND, text: string) = setText(GetDlgItem(hwnd, int32(IdDlgPairStatus)), text)

proc startPairing(hwnd: HWND) =
  ## A monitor token ("*": every program, read + refresh) without copying: the server shows the code, the user allows it.
  let url = dlgUrl(hwnd)
  if not (url.toLowerAscii.startsWith("http://") or url.toLowerAscii.startsWith("https://")):
    pairStatus(hwnd, "Enter the URL first (http:// or https://).")
    return
  gPair = Remote(url: withDefaultPort(url), insecure: dlgInsecure(hwnd))
  pairStatus(hwnd, "Asking ...")
  let started = pairStart(pairTransport, gPair.url, gPair.insecure, "*", getEnv("COMPUTERNAME") & " feeddaemonctl")
  if started.error.len > 0:
    pairStatus(hwnd, "Failed: " & started.error)
    return
  gPairId = started.requestId
  discard SetFocus(GetDlgItem(hwnd, IDCANCEL))   # the clicked button is disabled next: without this the dialog loses the keyboard (Esc)
  discard EnableWindow(GetDlgItem(hwnd, int32(IdDlgPair)), FALSE)
  pairStatus(hwnd, "Code " & started.code & ": allow it on the server (feeddaemonctl). Waiting ...")
  discard SetTimer(hwnd, PairTimerId, PairPollMs, nil)

proc pollPairing(hwnd: HWND) =
  # shortcut: polls on the UI thread (fast on a LAN), a stalled server freezes the dialog for the HTTP timeout
  let check = pairCheck(pairTransport, gPair.url, gPair.insecure, gPairId)
  if check.state in ["pending", "error"]: return
  discard KillTimer(hwnd, PairTimerId)
  gPairId = ""
  discard EnableWindow(GetDlgItem(hwnd, int32(IdDlgPair)), TRUE)
  case check.state
  of "approved":
    setText(GetDlgItem(hwnd, int32(IdDlgToken)), check.token)
    pairStatus(hwnd, "Access granted. Click OK to save.")
  of "denied": pairStatus(hwnd, "The request was denied on the server.")
  else: pairStatus(hwnd, "The request expired. Ask again.")

proc dlgProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  {.cast(gcsafe).}:
    case msg
    of WM_COMMAND:
      case int(LOWORD(wParam))
      of IDOK:
        let remote = Remote(name: windowText(GetDlgItem(hwnd, int32(IdDlgName))).strip(),
                       url: windowText(GetDlgItem(hwnd, int32(IdDlgUrl))).strip(),
                       token: windowText(GetDlgItem(hwnd, int32(IdDlgToken))).strip(),
                       insecure: SendMessageW(GetDlgItem(hwnd, int32(IdDlgInsecure)), BM_GETCHECK, 0, 0) == BST_CHECKED)
        if not (remote.url.toLowerAscii.startsWith("http://") or remote.url.toLowerAscii.startsWith("https://")):
          discard MessageBoxW(hwnd, "The URL must start with http:// or https://", Title, MB_OK or MB_ICONWARNING)
        elif remote.token.len == 0:
          discard MessageBoxW(hwnd, "Please enter the token of the external daemon.", Title, MB_OK or MB_ICONWARNING)
        else:
          gDlgResult = remote
          gDlgResult.url = withDefaultPort(remote.url)
          if gDlgResult.name.len == 0: gDlgResult.name = remote.url.split("://")[^1].split('/')[0]
          gDlgOk = true
          gDlgDone = true
      of IDCANCEL: gDlgDone = true
      of IdDlgPair: startPairing(hwnd)
      else: discard
      return 0
    of WM_TIMER:
      if wParam == PairTimerId and gPairId.len > 0: pollPairing(hwnd)
      return 0
    of WM_CLOSE:
      gDlgDone = true
      return 0
    else: discard
    DefWindowProcW(hwnd, msg, wParam, lParam)

proc editDaemon(owner: HWND, initial: Remote, caption: string): bool =
  ## Modal dialog: name, URL, token, "accept untrusted certificate". The result lands in gDlgResult.
  let moduleInstance = GetModuleHandleW(nil)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.lpfnWndProc = dlgProc
  windowClass.hInstance = moduleInstance
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  windowClass.lpszClassName = "FeedDaemonCtlDlg"
  discard RegisterClassExW(addr windowClass) # fails harmlessly when registered by an earlier call
  var clientRect = RECT(left: 0, top: 0, right: 470, bottom: 220)
  let style = DWORD(WS_POPUP or WS_CAPTION or WS_SYSMENU)
  discard AdjustWindowRect(addr clientRect, style, FALSE)
  let dialogWindow = CreateWindowExW(WS_EX_DLGMODALFRAME, "FeedDaemonCtlDlg", caption, style, CW_USEDEFAULT, CW_USEDEFAULT,
                            clientRect.right - clientRect.left, clientRect.bottom - clientRect.top, owner, 0, moduleInstance, nil)
  if dialogWindow == 0: return false
  proc child(className, text: string, id: int, style: DWORD, x, y, width, height: int, extendedStyle: DWORD = 0): HWND =
    result = CreateWindowExW(extendedStyle, className, text, WS_CHILD or WS_VISIBLE or style, int32(x), int32(y), int32(width), int32(height),
                             dialogWindow, HMENU(id), moduleInstance, nil)
    discard SendMessageW(result, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))
  discard child("STATIC", "Name:", 0, SS_LEFT, 12, 18, 90, 18)
  discard child("EDIT", initial.name, IdDlgName, ES_AUTOHSCROLL or WS_TABSTOP, 110, 14, 346, 22, WS_EX_CLIENTEDGE)
  discard child("STATIC", "URL (https://host[:8765]):", 0, SS_LEFT, 12, 50, 98, 18)
  discard child("EDIT", initial.url, IdDlgUrl, ES_AUTOHSCROLL or WS_TABSTOP, 110, 46, 346, 22, WS_EX_CLIENTEDGE)
  discard child("STATIC", "Token:", 0, SS_LEFT, 12, 82, 90, 18)
  discard child("EDIT", initial.token, IdDlgToken, ES_AUTOHSCROLL or WS_TABSTOP, 110, 78, 226, 22, WS_EX_CLIENTEDGE)
  discard child("BUTTON", "Request access...", IdDlgPair, BS_PUSHBUTTON or WS_TABSTOP, 342, 77, 114, 24)
  let insecureCheckbox = child("BUTTON", "Accept an untrusted / mismatching TLS certificate", IdDlgInsecure,
                  BS_AUTOCHECKBOX or WS_TABSTOP, 110, 110, 346, 20)
  if initial.insecure: discard SendMessageW(insecureCheckbox, BM_SETCHECK, BST_CHECKED, 0)
  discard child("STATIC", "No token? \"Request access...\" asks the server; allow it there.", IdDlgPairStatus,
                SS_LEFT, 110, 136, 346, 32)
  discard child("BUTTON", "OK", IDOK, BS_DEFPUSHBUTTON or WS_TABSTOP, 290, 180, 80, 26)
  discard child("BUTTON", "Cancel", IDCANCEL, BS_PUSHBUTTON or WS_TABSTOP, 376, 180, 80, 26)
  gPairId = ""
  # centre over the owner
  var ownerRect, dialogRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  discard GetWindowRect(dialogWindow, addr dialogRect)
  discard SetWindowPos(dialogWindow, 0, ownerRect.left + ((ownerRect.right - ownerRect.left) - (dialogRect.right - dialogRect.left)) div 2,
                       ownerRect.top + ((ownerRect.bottom - ownerRect.top) - (dialogRect.bottom - dialogRect.top)) div 2, 0, 0, SWP_NOSIZE or SWP_NOZORDER)
  gDlgDone = false
  gDlgOk = false
  discard EnableWindow(owner, FALSE)
  discard ShowWindow(dialogWindow, SW_SHOW)
  discard SetFocus(GetDlgItem(dialogWindow, int32(IdDlgName)))
  var message: MSG
  while not gDlgDone and GetMessageW(addr message, 0, 0, 0) > 0:
    if IsDialogMessageW(dialogWindow, addr message) == 0:
      discard TranslateMessage(addr message)
      discard DispatchMessageW(addr message)
  discard EnableWindow(owner, TRUE)
  discard DestroyWindow(dialogWindow)
  discard SetForegroundWindow(owner)
  gDlgOk

# -- Tabs ------------------------------------------------------------------------------

proc fillTabs() =
  let tab = ctl(IdTab)
  discard SendMessageW(tab, TCM_DELETEALLITEMS, 0, 0)
  proc add(tabIndex: int, name: string) =
    var text = +$name
    var item = TCITEMW(mask: TCIF_TEXT, pszText: text)
    discard SendMessageW(tab, TCM_INSERTITEMW, WPARAM(tabIndex), cast[LPARAM](addr item))
  add(0, "Local")
  for tabIndex, remote in gRemotes: add(tabIndex + 1, remote.name)
  discard SendMessageW(tab, TCM_SETCURSEL, WPARAM(gTab), 0)

proc switchTab(tabIndex: int) =
  ## Shows another daemon: forget what the previous one reported and poll the new one right away.
  gTab = clamp(tabIndex, 0, gRemotes.len)
  gData = newJObject()
  gSelectedApp = ""
  gRetLoaded = false
  SetWindowTextW(ctl(IdRetEdit), "")
  setRows(ctl(IdApps), @[])
  fillFeeds()
  updateButtons()
  startPoll()
  saveRemotes(gMain) # remembers the tab, too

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
  discard makeChild("STATIC", "Keep headlines (days, 0=forever):", IdRetLabel, SS_RIGHT)
  discard makeChild("EDIT", "", IdRetEdit, ES_NUMBER or ES_AUTOHSCROLL or WS_TABSTOP, WS_EX_CLIENTEDGE)
  discard SendMessageW(ctl(IdRetEdit), EM_SETLIMITTEXT, 4, 0)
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
      var cursorPoint: POINT
      discard GetCursorPos(addr cursorPoint)
      discard ScreenToClient(hwnd, addr cursorPoint)
      if gDragging or onSplitter(int(cursorPoint.y)):
        discard SetCursor(LoadCursorW(0, IDC_SIZENS))
        return TRUE
    of WM_LBUTTONDOWN:
      if onSplitter(int(cast[int16](HIWORD(lParam)))):
        gDragging = true
        discard SetCapture(hwnd)
      return 0
    of WM_MOUSEMOVE:
      if gDragging:
        var clientRect: RECT
        discard GetClientRect(hwnd, addr clientRect)
        gAppsListHeight = max(int(cast[int16](HIWORD(lParam))) - (64 + TabStripHeight) - SplitterHeight div 2, MinListHeight)
        layout(int(clientRect.right), int(clientRect.bottom))
        gAppsListHeight = gSplitApps # keep the clamped value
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
      let controlId = int(LOWORD(wParam))
      case controlId
      of IdStart, IdStop, IdInstall, IdUninstall:
        doServiceAction(hwnd, controlId)
        # elevated helpers finish asynchronously: look again a little later
        discard SetTimer(hwnd, TimerId, 1000, nil)
      of IdRefresh:
        if gSelectedApp.len > 0: startPoll(gSelectedApp)
      of IdLog: showLogWindow()
      of IdFolder: openPath(dataDir())
      of IdRetSave: saveRetention(hwnd)
      of IdAddDaemon:
        if editDaemon(hwnd, Remote(), "Add external daemon"):
          gRemotes.add gDlgResult
          fillTabs()
          switchTab(gRemotes.len)
          fillTabs()
      of IdEditDaemon:
        if gTab > 0 and editDaemon(hwnd, curRemote(), "Edit external daemon"):
          gRemotes[gTab - 1] = gDlgResult
          fillTabs()
          switchTab(gTab)
      of IdRemoveDaemon:
        if gTab > 0 and MessageBoxW(hwnd, "Remove the external daemon \"" & curRemote().name & "\" from this list?",
                                    Title, MB_YESNO or MB_ICONQUESTION) == IDYES:
          gRemotes.delete(gTab - 1)
          gTab -= 1
          fillTabs()
          switchTab(gTab)
      else: discard
      return 0
    of WM_NOTIFY:
      let notification = cast[ptr NMLISTVIEW](lParam)
      if int(notification.hdr.idFrom) == IdTab and int(cast[int32](notification.hdr.code)) == int(TCN_SELCHANGE):
        let selectedTab = int(SendMessageW(ctl(IdTab), TCM_GETCURSEL, 0, 0))
        if selectedTab >= 0 and selectedTab != gTab: switchTab(selectedTab)
        return 0
      let code = int(cast[int32](notification.hdr.code))
      if code == int(NM_RCLICK) and int(notification.hdr.idFrom) == IdFeeds:
        feedRowMenu(hwnd)
        return 0
      if code == int(LVN_COLUMNCLICK) and int(notification.hdr.idFrom) in [IdApps, IdFeeds]:
        let listIndex = if int(notification.hdr.idFrom) == IdApps: 0 else: 1
        let column = int(notification.iSubItem)
        gSortAscending[listIndex] = gSortColumn[listIndex] != column or not gSortAscending[listIndex]
        gSortColumn[listIndex] = column
        updateArrows(ctl(int(notification.hdr.idFrom)), listIndex)
        if listIndex == 0: fillApps() else: fillFeeds()
        saveRemotes(hwnd)
        return 0
      if not gUpdating and int(notification.hdr.idFrom) == IdApps and code == int(LVN_ITEMCHANGED) and
         (notification.uNewState and LVIS_SELECTED) != 0:
        let row = selectedRow(ctl(IdApps))
        let shown = gShownRows.getOrDefault(ctl(IdApps)) # sorted: the row index no longer matches gData
        if row >= 0 and row < shown.len:
          gSelectedApp = shown[row][0]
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
  if paramCount() == 2 and paramStr(1) == "--set-retention":   # the elevated helper of saveRetention
    var days = -1   # the daemon refuses it: invalid input must not become 0 = keep forever
    try: days = parseInt(paramStr(2))
    except ValueError: discard
    quit(if daemonCall(%*{"action": "set_config", "retention_days": days}).isOk: 0 else: 1)
  initLock(gLock)
  loadRemotes()
  var commonControls = TINITCOMMONCONTROLSEX(dwSize: DWORD(sizeof(TINITCOMMONCONTROLSEX)), dwICC: ICC_LISTVIEW_CLASSES or ICC_TAB_CLASSES)
  discard InitCommonControlsEx(addr commonControls)
  var windowClass: WNDCLASSEXW
  windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
  windowClass.lpfnWndProc = wndProc
  windowClass.hInstance = GetModuleHandleW(nil)
  windowClass.hCursor = LoadCursorW(0, IDC_ARROW)
  windowClass.hIcon = LoadIconW(0, IDI_APPLICATION)
  windowClass.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  windowClass.lpszClassName = "FeedDaemonCtl"
  if RegisterClassExW(addr windowClass) == 0: quit(1)
  let hwnd = CreateWindowExW(0, "FeedDaemonCtl", Title, WS_OVERLAPPEDWINDOW or WS_CLIPCHILDREN or WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT,
                             900, 560, 0, 0, windowClass.hInstance, nil)
  if hwnd == 0: quit(1)
  var message: MSG
  while GetMessageW(addr message, 0, 0, 0) > 0:
    if IsDialogMessageW(hwnd, addr message) == 0:
      discard TranslateMessage(addr message)
      discard DispatchMessageW(addr message)

main()
