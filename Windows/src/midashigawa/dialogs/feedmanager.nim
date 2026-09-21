## Modal "Manage Feeds" window: a list of the configured feeds (enable
## checkbox, display name, URL, status) with Add / Edit / Delete, Test
## Selected / Test All (HTTP checks on a worker thread that update the Status
## column live) and Move Up / Move Down. Works on a copy of the feed list; OK
## hands it back, the settings dialog saves it with its own OK/Apply.

import std/[strutils, atomics]
import winim/lean
import winim/inc/commctrl
import ../config
import ../fetcher
import ./wincontrols

const
  FM_CLASS   = "DTFeeds"
  EDIT_CLASS = "DTFeedEdit"
  FM_W = 664
  FM_H = 452

  IDC_LIST    = 5001
  IDC_ADD     = 5002
  IDC_EDIT    = 5003
  IDC_DELETE  = 5004
  IDC_TESTSEL = 5005
  IDC_TESTALL = 5006
  IDC_UP      = 5007
  IDC_DOWN    = 5008
  IDC_OK      = IDOK
  IDC_CANCEL  = IDCANCEL

  IDC_URL  = 5101
  IDC_NAME = 5102

  WM_TESTDONE  = WM_APP + 21
  TIMER_BUTTONS = 1

type
  TestArgs = object
    urls: seq[string]
    gen: int
    hwnd: HWND
    timeoutSec: int
    userAgent, proxy: string

var
  gDlg: HWND
  gFeeds: seq[FeedConfig]
  gAccepted: bool
  gTimeoutSec: int
  gUserAgent, gProxy: string
  gGen: int                                   # dialog instance; late test results of an older one are dropped
  gTestChan: Channel[tuple[gen: int, url, status, title: string]]
  gTestThread: Thread[TestArgs]
  gTestStarted: bool
  gTestRunning: Atomic[bool]

gTestChan.open()

# ── background tests ─────────────────────────────────────────────────────────

proc testWorker(a: TestArgs) {.thread.} =
  for url in a.urls:
    let r = checkFeed(url, a.timeoutSec, a.userAgent, a.proxy)
    gTestChan.send((a.gen, url, r.status, r.title))
    discard PostMessageW(a.hwnd, WM_TESTDONE, 0, 0)
  gTestRunning.store(false)
  discard PostMessageW(a.hwnd, WM_TESTDONE, 0, 0)

# ── list view helpers ────────────────────────────────────────────────────────

proc lv(hwnd: HWND): HWND = GetDlgItem(hwnd, IDC_LIST)

proc cellText(row, col: int, s: string, hwnd: HWND) =
  let w = newWideCString(s)
  var item: LVITEMW
  item.iSubItem = int32(col)
  item.pszText  = cast[LPWSTR](unsafeAddr w[0])
  discard SendMessageW(lv(hwnd), LVM_SETITEMTEXTW, WPARAM(row), cast[LPARAM](addr item))

proc setChecked(hwnd: HWND, row: int, on: bool) =
  var item: LVITEMW
  item.stateMask = LVIS_STATEIMAGEMASK
  item.state     = UINT((if on: 2 else: 1) shl 12)
  discard SendMessageW(lv(hwnd), LVM_SETITEMSTATE, WPARAM(row), cast[LPARAM](addr item))

proc isChecked(hwnd: HWND, row: int): bool =
  ((SendMessageW(lv(hwnd), LVM_GETITEMSTATE, WPARAM(row), LPARAM(LVIS_STATEIMAGEMASK)).int shr 12) == 2)

proc selectedRow(hwnd: HWND): int =
  SendMessageW(lv(hwnd), LVM_GETNEXTITEM, WPARAM(-1), LPARAM(LVNI_SELECTED)).int

proc syncChecks(hwnd: HWND) =
  ## The checkboxes live in the list view; copy them into the working list.
  if SendMessageW(lv(hwnd), LVM_GETITEMCOUNT, 0, 0).int != gFeeds.len: return
  for i in 0 ..< gFeeds.len: gFeeds[i].enabled = isChecked(hwnd, i)

proc updateButtons(hwnd: HWND) =
  let sel = selectedRow(hwnd)
  let has = sel >= 0
  let idle = not gTestRunning.load()
  proc on(id: int, v: bool) = discard EnableWindow(GetDlgItem(hwnd, id.int32), if v: TRUE else: FALSE)
  on IDC_EDIT, has
  on IDC_DELETE, has
  on IDC_UP, has and sel > 0
  on IDC_DOWN, has and sel < gFeeds.len - 1
  on IDC_TESTSEL, has and idle
  on IDC_TESTALL, gFeeds.len > 0 and idle

proc fillList(hwnd: HWND, select = -1) =
  ## Rebuilds the rows from the working list (keeping/putting the selection).
  discard SendMessageW(lv(hwnd), LVM_DELETEALLITEMS, 0, 0)
  for i, f in gFeeds:
    var item: LVITEMW
    item.mask = LVIF_TEXT
    item.iItem = int32(i)
    let empty = newWideCString("")
    item.pszText = cast[LPWSTR](unsafeAddr empty[0])
    discard SendMessageW(lv(hwnd), LVM_INSERTITEMW, 0, cast[LPARAM](addr item))
    setChecked(hwnd, i, f.enabled)
    cellText(i, 1, displayName(f), hwnd)
    cellText(i, 2, f.url, hwnd)
    cellText(i, 3, f.lastStatus, hwnd)
  if select >= 0 and select < gFeeds.len:
    var item: LVITEMW
    item.stateMask = LVIS_SELECTED or LVIS_FOCUSED
    item.state     = LVIS_SELECTED or LVIS_FOCUSED
    discard SendMessageW(lv(hwnd), LVM_SETITEMSTATE, WPARAM(select), cast[LPARAM](addr item))
    discard SendMessageW(lv(hwnd), LVM_ENSUREVISIBLE, WPARAM(select), 0)
  updateButtons(hwnd)

# ── Add / Edit sub-dialog ────────────────────────────────────────────────────

var
  gEdDlg: HWND
  gEdTitle: string
  gEdUrl, gEdName: string
  gEdAccepted: bool

proc validUrl(s: string): bool =
  let l = s.toLowerAscii()
  (l.startsWith("http://") and l.len > 7) or (l.startsWith("https://") and l.len > 8)

proc editWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    makeLabel(hwnd, "Feed URL:", 16, 16, 380, 18)
    discard makeEdit(hwnd, gEdUrl, 16, 36, 428, 22, IDC_URL)
    makeLabel(hwnd, "Display name (optional):", 16, 70, 380, 18)
    discard makeEdit(hwnd, gEdName, 16, 90, 428, 22, IDC_NAME)
    makeLabel(hwnd, "Empty: the feed's own title is used as the headline prefix.", 16, 118, 428, 18)
    makeButton(hwnd, "OK",     276, 148, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 364, 148, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    discard SetFocus(GetDlgItem(hwnd, IDC_URL))
    result = 0
  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_OK:
      let url = getEditTextW(hwnd, IDC_URL).strip()
      if not validUrl(url):
        discard MessageBoxW(hwnd, "Please enter an http:// or https:// feed URL.",
                            "Feed URL", MB_OK or MB_ICONWARNING)
        discard SetFocus(GetDlgItem(hwnd, IDC_URL))
      else:
        gEdUrl = url
        gEdName = getEditTextW(hwnd, IDC_NAME).strip()
        gEdAccepted = true
        DestroyWindow(hwnd)
    elif id == IDC_CANCEL:
      DestroyWindow(hwnd)
    result = 0
  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc registerClass(name: string, proc0: WNDPROC) =
  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = proc0
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
  let wsClass      = +$name
  wc.lpszClassName = wsClass
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)

var edClassRegistered = false

proc showFeedEditDialog(owner: HWND, title: string, url, name: var string): bool =
  if not edClassRegistered:
    registerClass(EDIT_CLASS, editWndProc)
    edClassRegistered = true
  gEdUrl = url; gEdName = name; gEdAccepted = false
  gEdDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), EDIT_CLASS, title,
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, 476, 230, owner, 0, GetModuleHandleW(nil), nil)
  runModal(owner, gEdDlg)
  if gEdAccepted:
    url = gEdUrl; name = gEdName
  result = gEdAccepted

# ── manager window ───────────────────────────────────────────────────────────

proc startTest(hwnd: HWND, urls: seq[string]) =
  if urls.len == 0 or gTestRunning.load(): return
  if gTestStarted: joinThread(gTestThread)   # the previous run has finished
  gTestRunning.store(true)
  gTestStarted = true
  for i in 0 ..< gFeeds.len:
    if gFeeds[i].url in urls:
      gFeeds[i].lastStatus = "Testing..."
      cellText(i, 3, gFeeds[i].lastStatus, hwnd)
  updateButtons(hwnd)
  createThread(gTestThread, testWorker, TestArgs(urls: urls, gen: gGen, hwnd: hwnd,
    timeoutSec: gTimeoutSec, userAgent: gUserAgent, proxy: gProxy))

proc editSelected(hwnd: HWND) =
  let sel = selectedRow(hwnd)
  if sel < 0: return
  syncChecks(hwnd)
  var url = gFeeds[sel].url
  var name = gFeeds[sel].customName
  if not showFeedEditDialog(hwnd, "Edit Feed", url, name): return
  if url != gFeeds[sel].url:
    gFeeds[sel].url = url
    gFeeds[sel].title = ""
    gFeeds[sel].lastStatus = "Untested"
  gFeeds[sel].customName = name
  fillList(hwnd, sel)

proc headerCustomDraw(lParam: LPARAM, header: HWND): LRESULT =
  ## Dark mode: the themed column header paints black text on dark, so draw the
  ## cells ourselves (CDDS_ITEMPREPAINT -> skip the default).
  let cd = cast[LPNMCUSTOMDRAW](lParam)
  if cd.dwDrawStage == CDDS_PREPAINT: return CDRF_NOTIFYITEMDRAW
  if cd.dwDrawStage == CDDS_ITEMPREPAINT:
    var buf: array[64, WCHAR]
    var item: HDITEMW
    item.mask = HDI_TEXT
    item.pszText = cast[LPWSTR](addr buf[0])
    item.cchTextMax = 63
    discard SendMessageW(header, HDM_GETITEMW, WPARAM(cd.dwItemSpec), cast[LPARAM](addr item))
    var rc = cd.rc
    let bg = CreateSolidBrush(COLORREF(0x00303030))
    discard FillRect(cd.hdc, addr rc, bg)
    discard DeleteObject(cast[HGDIOBJ](bg))
    discard SetBkMode(cd.hdc, TRANSPARENT)
    discard SetTextColor(cd.hdc, DarkText)
    rc.left += 6
    discard DrawTextW(cd.hdc, cast[LPWSTR](addr buf[0]), -1, addr rc,
                      DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX)
    return CDRF_SKIPDEFAULT
  CDRF_DODEFAULT

proc listSubclassProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                      idSubclass: UINT_PTR, refData: DWORD_PTR): LRESULT {.stdcall.} =
  # the header reports its custom-draw stages to its parent, the list view
  if msg == WM_NOTIFY and darkThemeActive():
    let hdr = cast[ptr NMHDR](lParam)
    if hdr.code == UINT(NM_CUSTOMDRAW) and hdr.hwndFrom == HWND(SendMessageW(hwnd, 0x101F, 0, 0)):
      return headerCustomDraw(lParam, hdr.hwndFrom)
  DefSubclassProc(hwnd, msg, wParam, lParam)

proc feedManagerWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    let list = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "SysListView32", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or LVS_REPORT or LVS_SINGLESEL or LVS_SHOWSELALWAYS),
      12, 12, 496, 340, hwnd, HMENU(IDC_LIST), GetModuleHandleW(nil), nil)
    discard SendMessageW(list, LVM_SETEXTENDEDLISTVIEWSTYLE, 0,
      LPARAM(LVS_EX_CHECKBOXES or LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER))
    var col = 0'i32
    for (title, w) in [("Enabled", 64'i32), ("Display Name", 150'i32), ("URL", 150'i32), ("Status", 110'i32)]:
      let wt = newWideCString(title)
      var c: LVCOLUMNW
      c.mask    = LVCF_TEXT or LVCF_WIDTH
      c.cx      = w
      c.pszText = cast[LPWSTR](unsafeAddr wt[0])
      discard SendMessageW(list, LVM_INSERTCOLUMNW, WPARAM(col), cast[LPARAM](addr c))
      inc col
    makeButton(hwnd, "Add...",         520,  12, 112, 28, IDC_ADD)
    makeButton(hwnd, "Edit...",        520,  46, 112, 28, IDC_EDIT)
    makeButton(hwnd, "Delete",         520,  80, 112, 28, IDC_DELETE)
    makeButton(hwnd, "Test Selected",  520, 142, 112, 28, IDC_TESTSEL)
    makeButton(hwnd, "Test All",       520, 176, 112, 28, IDC_TESTALL)
    makeButton(hwnd, "Move Up",        520, 238, 112, 28, IDC_UP)
    makeButton(hwnd, "Move Down",      520, 272, 112, 28, IDC_DOWN)
    makeButton(hwnd, "OK",     456, 366, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 544, 366, 88, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    darkListColors(list)
    discard SetWindowSubclass(list, listSubclassProc, 1, 0)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    fillList(hwnd, if gFeeds.len > 0: 0 else: -1)
    discard SetTimer(hwnd, TIMER_BUTTONS, 500, nil)   # re-enables the Test buttons when a run ends
    result = 0

  of WM_NOTIFY:
    let hdr = cast[ptr NMHDR](lParam)
    if hdr.idFrom == UINT_PTR(IDC_LIST):
      if hdr.code == UINT(LVN_ITEMCHANGED): updateButtons(hwnd)
      elif hdr.code == UINT(NM_DBLCLK): editSelected(hwnd)
    result = 0

  of WM_TIMER:
    updateButtons(hwnd)
    result = 0

  of WM_TESTDONE:
    while true:
      let r = gTestChan.tryRecv()
      if not r.dataAvailable: break
      if r.msg.gen != gGen: continue
      for i in 0 ..< gFeeds.len:
        if gFeeds[i].url == r.msg.url:
          gFeeds[i].lastStatus = r.msg.status
          cellText(i, 3, r.msg.status, hwnd)
          if r.msg.title.len > 0 and gFeeds[i].title != r.msg.title:
            gFeeds[i].title = r.msg.title
            cellText(i, 1, displayName(gFeeds[i]), hwnd)
    updateButtons(hwnd)
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    case id
    of IDC_ADD:
      syncChecks(hwnd)
      var url = ""; var name = ""
      if showFeedEditDialog(hwnd, "Add Feed", url, name):
        var dup = false
        for f in gFeeds:
          if f.url == url: dup = true
        if dup:
          discard MessageBoxW(hwnd, "This feed is already in the list.", "Add Feed", MB_OK or MB_ICONINFORMATION)
        else:
          gFeeds.add(newFeed(url, name))
          fillList(hwnd, gFeeds.len - 1)
    of IDC_EDIT: editSelected(hwnd)
    of IDC_DELETE:
      let sel = selectedRow(hwnd)
      if sel >= 0:
        syncChecks(hwnd)
        gFeeds.delete(sel)
        fillList(hwnd, min(sel, gFeeds.len - 1))
    of IDC_UP, IDC_DOWN:
      let sel = selectedRow(hwnd)
      let to = if id == IDC_UP: sel - 1 else: sel + 1
      if sel >= 0 and to >= 0 and to < gFeeds.len:
        syncChecks(hwnd)
        swap(gFeeds[sel], gFeeds[to])
        fillList(hwnd, to)
    of IDC_TESTSEL:
      let sel = selectedRow(hwnd)
      if sel >= 0: startTest(hwnd, @[gFeeds[sel].url])
    of IDC_TESTALL:
      var urls: seq[string]
      for f in gFeeds: urls.add(f.url)
      startTest(hwnd, urls)
    of IDC_OK:
      syncChecks(hwnd)
      gAccepted = true
      DestroyWindow(hwnd)
    of IDC_CANCEL:
      DestroyWindow(hwnd)
    else: discard
    result = 0

  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0

  of WM_DESTROY:
    discard KillTimer(hwnd, TIMER_BUTTONS)
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

var fmClassRegistered = false

proc showFeedManagerDialog*(hwndParent: HWND, feeds: var seq[FeedConfig],
                            timeoutSec: int, userAgent, proxy: string): bool =
  ## Modal. Returns true and updates `feeds` (order, names, enabled flags,
  ## statuses) only when OK was pressed. `timeoutSec`/`userAgent`/`proxy` are
  ## what the Test buttons use for their requests.
  if not fmClassRegistered:
    InitCommonControls()
    registerClass(FM_CLASS, feedManagerWndProc)
    fmClassRegistered = true
  gFeeds = feeds; gAccepted = false
  gTimeoutSec = max(1, timeoutSec); gUserAgent = userAgent; gProxy = proxy
  inc gGen
  gDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), FM_CLASS, "Manage Feeds",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, FM_W, FM_H, hwndParent, 0, GetModuleHandleW(nil), nil)
  runModal(hwndParent, gDlg)
  if gAccepted: feeds = gFeeds
  result = gAccepted
