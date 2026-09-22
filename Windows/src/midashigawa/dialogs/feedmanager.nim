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
import ../opml
import ./wincontrols

const
  FM_CLASS*   = "DTFeeds"
  EDIT_CLASS* = "DTFeedEdit"
  GLOBALFILTERS_CLASS* = "DTGlobalFilters"
  HIGHLIGHTKEYWORDS_CLASS* = "DTHighlightKeywords"
  FM_W = 664
  FM_H = 502

  IDC_LIST*    = 5001
  IDC_ADD*     = 5002
  IDC_EDIT*    = 5003
  IDC_DELETE*  = 5004
  IDC_TESTSEL* = 5005
  IDC_TESTALL* = 5006
  IDC_UP*      = 5007
  IDC_DOWN*    = 5008
  IDC_GLOBALFILTERS* = 5009
  IDC_HIGHLIGHTKEYWORDS* = 5010
  IDC_IMPORTOPML* = 5011
  IDC_EXPORTOPML* = 5012
  IDC_OK*      = IDOK
  IDC_CANCEL*  = IDCANCEL

  IDC_URL*     = 5101
  IDC_NAME*    = 5102
  IDC_EXCLUDE* = 5103
  IDC_GLOBALFILTERS_TEXT* = 5104
  IDC_HIGHLIGHT* = 5105
  IDC_HIGHLIGHTKEYWORDS_TEXT* = 5106
  IDC_REFRESHOVERRIDE* = 5107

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
  gGlobalFilters: seq[string]
  gHighlightKeywords: seq[string]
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

proc testWorker(args: TestArgs) {.thread.} =
  for url in args.urls:
    let checkResult = checkFeed(url, args.timeoutSec, args.userAgent, args.proxy)
    gTestChan.send((args.gen, url, checkResult.status, checkResult.title))
    discard PostMessageW(args.hwnd, WM_TESTDONE, 0, 0)
  gTestRunning.store(false)
  discard PostMessageW(args.hwnd, WM_TESTDONE, 0, 0)

# ── list view helpers ────────────────────────────────────────────────────────

proc listView(hwnd: HWND): HWND = GetDlgItem(hwnd, IDC_LIST)

proc cellText(row, col: int, text: string, hwnd: HWND) =
  let wideText = newWideCString(text)
  var item: LVITEMW
  item.iSubItem = int32(col)
  item.pszText  = cast[LPWSTR](unsafeAddr wideText[0])
  discard SendMessageW(listView(hwnd), LVM_SETITEMTEXTW, WPARAM(row), cast[LPARAM](addr item))

proc setChecked(hwnd: HWND, row: int, on: bool) =
  var item: LVITEMW
  item.stateMask = LVIS_STATEIMAGEMASK
  item.state     = UINT((if on: 2 else: 1) shl 12)
  discard SendMessageW(listView(hwnd), LVM_SETITEMSTATE, WPARAM(row), cast[LPARAM](addr item))

proc isChecked(hwnd: HWND, row: int): bool =
  ((SendMessageW(listView(hwnd), LVM_GETITEMSTATE, WPARAM(row), LPARAM(LVIS_STATEIMAGEMASK)).int shr 12) == 2)

proc selectedRow(hwnd: HWND): int =
  SendMessageW(listView(hwnd), LVM_GETNEXTITEM, WPARAM(-1), LPARAM(LVNI_SELECTED)).int

proc syncChecks(hwnd: HWND) =
  ## The checkboxes live in the list view; copy them into the working list.
  if SendMessageW(listView(hwnd), LVM_GETITEMCOUNT, 0, 0).int != gFeeds.len: return
  for idx in 0 ..< gFeeds.len: gFeeds[idx].enabled = isChecked(hwnd, idx)

proc updateButtons(hwnd: HWND) =
  let selectedIndex = selectedRow(hwnd)
  let hasSelection = selectedIndex >= 0
  let testsIdle = not gTestRunning.load()
  proc setEnabled(id: int, enable: bool) = discard EnableWindow(GetDlgItem(hwnd, id.int32), if enable: TRUE else: FALSE)
  setEnabled IDC_EDIT, hasSelection
  setEnabled IDC_DELETE, hasSelection
  setEnabled IDC_UP, hasSelection and selectedIndex > 0
  setEnabled IDC_DOWN, hasSelection and selectedIndex < gFeeds.len - 1
  setEnabled IDC_TESTSEL, hasSelection and testsIdle
  setEnabled IDC_TESTALL, gFeeds.len > 0 and testsIdle

proc fillList(hwnd: HWND, select = -1) =
  ## Rebuilds the rows from the working list (keeping/putting the selection).
  discard SendMessageW(listView(hwnd), LVM_DELETEALLITEMS, 0, 0)
  for idx, feed in gFeeds:
    var item: LVITEMW
    item.mask = LVIF_TEXT
    item.iItem = int32(idx)
    let empty = newWideCString("")
    item.pszText = cast[LPWSTR](unsafeAddr empty[0])
    discard SendMessageW(listView(hwnd), LVM_INSERTITEMW, 0, cast[LPARAM](addr item))
    setChecked(hwnd, idx, feed.enabled)
    cellText(idx, 1, displayName(feed), hwnd)
    cellText(idx, 2, feed.url, hwnd)
    cellText(idx, 3, feed.lastStatus, hwnd)
  if select >= 0 and select < gFeeds.len:
    var item: LVITEMW
    item.stateMask = LVIS_SELECTED or LVIS_FOCUSED
    item.state     = LVIS_SELECTED or LVIS_FOCUSED
    discard SendMessageW(listView(hwnd), LVM_SETITEMSTATE, WPARAM(select), cast[LPARAM](addr item))
    discard SendMessageW(listView(hwnd), LVM_ENSUREVISIBLE, WPARAM(select), 0)
  updateButtons(hwnd)

# ── Add / Edit sub-dialog ────────────────────────────────────────────────────

var
  gEdDlg: HWND
  gEdUrl, gEdName, gEdExclude, gEdHighlight: string
  gEdRefreshOverride: int
  gEdAccepted: bool

proc editWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    makeLabel(hwnd, "Feed URL:", 16, 16, 380, 18)
    discard makeEdit(hwnd, gEdUrl, 16, 36, 428, 22, IDC_URL)
    makeLabel(hwnd, "Display name (optional):", 16, 70, 380, 18)
    discard makeEdit(hwnd, gEdName, 16, 90, 428, 22, IDC_NAME)
    makeLabel(hwnd, "Empty: the feed's own title is used as the headline prefix.", 16, 118, 428, 18)
    makeLabel(hwnd, "Exclude keywords (comma-separated, this feed only):", 16, 148, 428, 18)
    discard makeEdit(hwnd, gEdExclude, 16, 168, 428, 22, IDC_EXCLUDE)
    makeLabel(hwnd, "Highlight keywords (comma-separated, this feed only):", 16, 200, 428, 18)
    discard makeEdit(hwnd, gEdHighlight, 16, 220, 428, 22, IDC_HIGHLIGHT)
    makeLabel(hwnd, "Refresh interval override (minutes, blank = use global):", 16, 252, 428, 18)
    let overrideText = if gEdRefreshOverride > 0: $gEdRefreshOverride else: ""
    discard makeEdit(hwnd, overrideText, 16, 272, 100, 22, IDC_REFRESHOVERRIDE)
    makeButton(hwnd, "OK",     276, 312, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 364, 312, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    discard SetFocus(GetDlgItem(hwnd, IDC_URL))
    result = 0
  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_OK:
      let url = normalizeFeedUrl(getEditTextW(hwnd, IDC_URL))
      if not isFeedUrl(url):
        discard MessageBoxW(hwnd, "Please enter an http:// or https:// feed URL.",
                            "Feed URL", MB_OK or MB_ICONWARNING)
        discard SetFocus(GetDlgItem(hwnd, IDC_URL))
      else:
        gEdUrl = url
        gEdName = getEditTextW(hwnd, IDC_NAME).strip()
        gEdExclude = getEditTextW(hwnd, IDC_EXCLUDE).strip()
        gEdHighlight = getEditTextW(hwnd, IDC_HIGHLIGHT).strip()
        gEdRefreshOverride = max(0, getSpinInt(hwnd, IDC_REFRESHOVERRIDE))
        gEdAccepted = true
        DestroyWindow(hwnd)
    elif ctrlId == IDC_CANCEL:
      DestroyWindow(hwnd)
    result = 0
  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showFeedEditDialog(owner: HWND, title: string, url, name, exclude, highlight: var string,
                        refreshOverride: var int): bool =
  registerDialogClass(EDIT_CLASS, editWndProc)
  gEdUrl = url; gEdName = name; gEdExclude = exclude; gEdHighlight = highlight
  gEdRefreshOverride = refreshOverride; gEdAccepted = false
  gEdDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), EDIT_CLASS, title,
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, 476, 392, owner, 0, GetModuleHandleW(nil), nil)
  runModal(owner, gEdDlg)
  if gEdAccepted:
    url = gEdUrl; name = gEdName; exclude = gEdExclude; highlight = gEdHighlight
    refreshOverride = gEdRefreshOverride
  result = gEdAccepted

# ── Global Filters sub-dialog ────────────────────────────────────────────────

var
  gGfDlg: HWND
  gGfText: string
  gGfAccepted: bool

proc globalFiltersWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    makeLabel(hwnd, "One keyword per line or comma-separated:", 16, 16, 428, 18)
    discard makeEdit(hwnd, gGfText, 16, 36, 428, 160, IDC_GLOBALFILTERS_TEXT, multiline = true)
    makeButton(hwnd, "OK",     276, 208, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 364, 208, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    discard SetFocus(GetDlgItem(hwnd, IDC_GLOBALFILTERS_TEXT))
    result = 0
  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_OK:
      gGfText = getEditTextW(hwnd, IDC_GLOBALFILTERS_TEXT)
      gGfAccepted = true
      DestroyWindow(hwnd)
    elif ctrlId == IDC_CANCEL:
      DestroyWindow(hwnd)
    result = 0
  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showGlobalFiltersDialog(owner: HWND, filters: var seq[string]): bool =
  registerDialogClass(GLOBALFILTERS_CLASS, globalFiltersWndProc)
  gGfText = joinKeywords(filters); gGfAccepted = false
  gGfDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), GLOBALFILTERS_CLASS, "Global Filters",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, 476, 290, owner, 0, GetModuleHandleW(nil), nil)
  runModal(owner, gGfDlg)
  if gGfAccepted:
    filters = parseKeywords(gGfText)
  result = gGfAccepted

# ── Highlight Keywords sub-dialog ────────────────────────────────────────────

var
  gHkDlg: HWND
  gHkText: string
  gHkAccepted: bool

proc highlightKeywordsWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    makeLabel(hwnd, "One keyword per line or comma-separated:", 16, 16, 428, 18)
    discard makeEdit(hwnd, gHkText, 16, 36, 428, 160, IDC_HIGHLIGHTKEYWORDS_TEXT, multiline = true)
    makeButton(hwnd, "OK",     276, 208, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 364, 208, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    discard SetFocus(GetDlgItem(hwnd, IDC_HIGHLIGHTKEYWORDS_TEXT))
    result = 0
  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_OK:
      gHkText = getEditTextW(hwnd, IDC_HIGHLIGHTKEYWORDS_TEXT)
      gHkAccepted = true
      DestroyWindow(hwnd)
    elif ctrlId == IDC_CANCEL:
      DestroyWindow(hwnd)
    result = 0
  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showHighlightKeywordsDialog(owner: HWND, keywords: var seq[string]): bool =
  registerDialogClass(HIGHLIGHTKEYWORDS_CLASS, highlightKeywordsWndProc)
  gHkText = joinKeywords(keywords); gHkAccepted = false
  gHkDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), HIGHLIGHTKEYWORDS_CLASS, "Highlight Keywords",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, 476, 290, owner, 0, GetModuleHandleW(nil), nil)
  runModal(owner, gHkDlg)
  if gHkAccepted:
    keywords = parseKeywords(gHkText)
  result = gHkAccepted

# ── manager window ───────────────────────────────────────────────────────────

proc startTest(hwnd: HWND, urls: seq[string]) =
  if urls.len == 0 or gTestRunning.load(): return
  if gTestStarted: joinThread(gTestThread)   # the previous run has finished
  gTestRunning.store(true)
  gTestStarted = true
  for idx in 0 ..< gFeeds.len:
    if gFeeds[idx].url in urls:
      gFeeds[idx].lastStatus = "Testing..."
      cellText(idx, 3, gFeeds[idx].lastStatus, hwnd)
  updateButtons(hwnd)
  createThread(gTestThread, testWorker, TestArgs(urls: urls, gen: gGen, hwnd: hwnd,
    timeoutSec: gTimeoutSec, userAgent: gUserAgent, proxy: gProxy))

var pickFile*: proc(save: bool): string {.nimcall.}   # test seam: replaces the common file dialog

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.opml; "" when cancelled.
  if not pickFile.isNil: return pickFile(save)
  pickFileDialog(hwnd, save, "OPML files (*.opml)", "*.opml", "midashigawa-feeds.opml", "opml")

proc doImportOpml(hwnd: HWND) =
  let path = fileDialog(hwnd, false)
  if path.len == 0: return
  if not isOpmlFile(path):
    discard MessageBoxW(hwnd, "This is not an OPML file.", "Import OPML", MB_OK or MB_ICONWARNING)
    return
  let imported = loadOpmlFile(path)
  var added = 0
  for feed in imported:
    var isDuplicate = false
    for existing in gFeeds:
      if existing.url == feed.url: isDuplicate = true
    if not isDuplicate:
      gFeeds.add(feed)
      inc added
  fillList(hwnd, gFeeds.len - 1)
  let skipped = imported.len - added
  var summary = $added & (if added == 1: " feed" else: " feeds") & " imported"
  if skipped > 0: summary.add(" (" & $skipped & " already present)")
  discard MessageBoxW(hwnd, summary & ".", "Import OPML", MB_OK or MB_ICONINFORMATION)

proc doExportOpml(hwnd: HWND) =
  syncChecks(hwnd)
  let path = fileDialog(hwnd, true)
  if path.len == 0: return
  try:
    saveOpmlFile(gFeeds, path)
  except CatchableError as err:
    discard MessageBoxW(hwnd, newWideCString("Could not write the file:\n" & err.msg),
                        "Export OPML", MB_OK or MB_ICONERROR)

proc editSelected(hwnd: HWND) =
  let selectedIndex = selectedRow(hwnd)
  if selectedIndex < 0: return
  syncChecks(hwnd)
  var url = gFeeds[selectedIndex].url
  var name = gFeeds[selectedIndex].customName
  var exclude = joinKeywords(gFeeds[selectedIndex].excludeTitles)
  var highlight = joinKeywords(gFeeds[selectedIndex].highlightTitles)
  var refreshOverride = gFeeds[selectedIndex].refreshIntervalMinutes
  if not showFeedEditDialog(hwnd, "Edit Feed", url, name, exclude, highlight, refreshOverride): return
  if url != gFeeds[selectedIndex].url:
    gFeeds[selectedIndex].url = url
    gFeeds[selectedIndex].title = ""
    gFeeds[selectedIndex].lastStatus = "Untested"
  gFeeds[selectedIndex].customName = name
  gFeeds[selectedIndex].excludeTitles = parseKeywords(exclude)
  gFeeds[selectedIndex].highlightTitles = parseKeywords(highlight)
  gFeeds[selectedIndex].refreshIntervalMinutes = refreshOverride
  fillList(hwnd, selectedIndex)

proc headerCustomDraw(lParam: LPARAM, header: HWND): LRESULT =
  ## Dark mode: the themed column header paints black text on dark, so draw the
  ## cells ourselves (CDDS_ITEMPREPAINT -> skip the default).
  let customDraw = cast[LPNMCUSTOMDRAW](lParam)
  if customDraw.dwDrawStage == CDDS_PREPAINT: return CDRF_NOTIFYITEMDRAW
  if customDraw.dwDrawStage == CDDS_ITEMPREPAINT:
    var headerText: array[64, WCHAR]
    var item: HDITEMW
    item.mask = HDI_TEXT
    item.pszText = cast[LPWSTR](addr headerText[0])
    item.cchTextMax = 63
    discard SendMessageW(header, HDM_GETITEMW, WPARAM(customDraw.dwItemSpec), cast[LPARAM](addr item))
    var itemRect = customDraw.rc
    let bgBrush = CreateSolidBrush(COLORREF(0x00303030))
    discard FillRect(customDraw.hdc, addr itemRect, bgBrush)
    discard DeleteObject(cast[HGDIOBJ](bgBrush))
    discard SetBkMode(customDraw.hdc, TRANSPARENT)
    discard SetTextColor(customDraw.hdc, DarkText)
    itemRect.left += 6
    discard DrawTextW(customDraw.hdc, cast[LPWSTR](addr headerText[0]), -1, addr itemRect,
                      DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX)
    return CDRF_SKIPDEFAULT
  CDRF_DODEFAULT

proc listSubclassProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                      idSubclass: UINT_PTR, refData: DWORD_PTR): LRESULT {.stdcall.} =
  # the header reports its custom-draw stages to its parent, the list view
  if msg == WM_NOTIFY and darkThemeActive():
    let notifyHeader = cast[ptr NMHDR](lParam)
    if notifyHeader.code == UINT(NM_CUSTOMDRAW) and notifyHeader.hwndFrom == HWND(SendMessageW(hwnd, 0x101F, 0, 0)):
      return headerCustomDraw(lParam, notifyHeader.hwndFrom)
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
    for (title, colWidth) in [("Enabled", 64'i32), ("Display Name", 150'i32), ("URL", 150'i32), ("Status", 110'i32)]:
      let wideTitle = newWideCString(title)
      var colInfo: LVCOLUMNW
      colInfo.mask    = LVCF_TEXT or LVCF_WIDTH
      colInfo.cx      = colWidth
      colInfo.pszText = cast[LPWSTR](unsafeAddr wideTitle[0])
      discard SendMessageW(list, LVM_INSERTCOLUMNW, WPARAM(col), cast[LPARAM](addr colInfo))
      inc col
    makeButton(hwnd, "Add...",         520,  12, 112, 28, IDC_ADD)
    makeButton(hwnd, "Edit...",        520,  46, 112, 28, IDC_EDIT)
    makeButton(hwnd, "Delete",         520,  80, 112, 28, IDC_DELETE)
    makeButton(hwnd, "Test Selected",  520, 142, 112, 28, IDC_TESTSEL)
    makeButton(hwnd, "Test All",       520, 176, 112, 28, IDC_TESTALL)
    makeButton(hwnd, "Global Filters...", 520, 210, 112, 28, IDC_GLOBALFILTERS)
    makeButton(hwnd, "Move Up",        520, 238, 112, 28, IDC_UP)
    makeButton(hwnd, "Move Down",      520, 272, 112, 28, IDC_DOWN)
    makeButton(hwnd, "Highlight Keywords...", 520, 306, 112, 28, IDC_HIGHLIGHTKEYWORDS)
    makeButton(hwnd, "Import OPML...", 520, 344, 112, 28, IDC_IMPORTOPML)
    makeButton(hwnd, "Export OPML...", 520, 378, 112, 28, IDC_EXPORTOPML)
    makeButton(hwnd, "OK",     456, 416, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", 544, 416, 88, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    darkListColors(list)
    discard SetWindowSubclass(list, listSubclassProc, 1, 0)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    fillList(hwnd, if gFeeds.len > 0: 0 else: -1)
    discard SetTimer(hwnd, TIMER_BUTTONS, 500, nil)   # re-enables the Test buttons when a run ends
    result = 0

  of WM_NOTIFY:
    let notifyHeader = cast[ptr NMHDR](lParam)
    if notifyHeader.idFrom == UINT_PTR(IDC_LIST):
      if notifyHeader.code == UINT(LVN_ITEMCHANGED): updateButtons(hwnd)
      elif notifyHeader.code == UINT(NM_DBLCLK): editSelected(hwnd)
    result = 0

  of WM_TIMER:
    updateButtons(hwnd)
    result = 0

  of WM_TESTDONE:
    while true:
      let testResult = gTestChan.tryRecv()
      if not testResult.dataAvailable: break
      if testResult.msg.gen != gGen: continue
      for idx in 0 ..< gFeeds.len:
        if gFeeds[idx].url == testResult.msg.url:
          gFeeds[idx].lastStatus = testResult.msg.status
          cellText(idx, 3, testResult.msg.status, hwnd)
          if testResult.msg.title.len > 0 and gFeeds[idx].title != testResult.msg.title:
            gFeeds[idx].title = testResult.msg.title
            cellText(idx, 1, displayName(gFeeds[idx]), hwnd)
    updateButtons(hwnd)
    result = 0

  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    case ctrlId
    of IDC_ADD:
      syncChecks(hwnd)
      var url = ""; var name = ""; var exclude = ""; var highlight = ""; var refreshOverride = 0
      if showFeedEditDialog(hwnd, "Add Feed", url, name, exclude, highlight, refreshOverride):
        var isDuplicate = false
        for feed in gFeeds:
          if feed.url == url: isDuplicate = true
        if isDuplicate:
          discard MessageBoxW(hwnd, "This feed is already in the list.", "Add Feed", MB_OK or MB_ICONINFORMATION)
        else:
          gFeeds.add(newFeed(url, name))
          gFeeds[^1].excludeTitles = parseKeywords(exclude)
          gFeeds[^1].highlightTitles = parseKeywords(highlight)
          gFeeds[^1].refreshIntervalMinutes = refreshOverride
          fillList(hwnd, gFeeds.len - 1)
    of IDC_EDIT: editSelected(hwnd)
    of IDC_DELETE:
      let selectedIndex = selectedRow(hwnd)
      if selectedIndex >= 0:
        let prompt = "Delete \"" & displayName(gFeeds[selectedIndex]) & "\"?"
        if MessageBoxW(hwnd, prompt, "Delete Feed", MB_YESNO or MB_ICONWARNING) == IDYES:
          syncChecks(hwnd)
          gFeeds.delete(selectedIndex)
          fillList(hwnd, min(selectedIndex, gFeeds.len - 1))
    of IDC_UP, IDC_DOWN:
      let selectedIndex = selectedRow(hwnd)
      let targetIndex = if ctrlId == IDC_UP: selectedIndex - 1 else: selectedIndex + 1
      if selectedIndex >= 0 and targetIndex >= 0 and targetIndex < gFeeds.len:
        syncChecks(hwnd)
        swap(gFeeds[selectedIndex], gFeeds[targetIndex])
        fillList(hwnd, targetIndex)
    of IDC_TESTSEL:
      let selectedIndex = selectedRow(hwnd)
      if selectedIndex >= 0: startTest(hwnd, @[gFeeds[selectedIndex].url])
    of IDC_TESTALL:
      var urls: seq[string]
      for feed in gFeeds: urls.add(feed.url)
      startTest(hwnd, urls)
    of IDC_GLOBALFILTERS:
      discard showGlobalFiltersDialog(hwnd, gGlobalFilters)
    of IDC_HIGHLIGHTKEYWORDS:
      discard showHighlightKeywordsDialog(hwnd, gHighlightKeywords)
    of IDC_IMPORTOPML: doImportOpml(hwnd)
    of IDC_EXPORTOPML: doExportOpml(hwnd)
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

proc showFeedManagerDialog*(hwndParent: HWND, feeds: var seq[FeedConfig], globalFilters: var seq[string],
                            highlightKeywords: var seq[string],
                            timeoutSec: int, userAgent, proxy: string): bool =
  ## Modal. Returns true and updates `feeds` (order, names, enabled flags,
  ## statuses, exclude/highlight keywords), `globalFilters` and
  ## `highlightKeywords` only when OK was pressed. `timeoutSec`/`userAgent`/
  ## `proxy` are what the Test buttons use for their requests.
  InitCommonControls()
  registerDialogClass(FM_CLASS, feedManagerWndProc)
  gFeeds = feeds; gGlobalFilters = globalFilters; gHighlightKeywords = highlightKeywords; gAccepted = false
  gTimeoutSec = max(1, timeoutSec); gUserAgent = userAgent; gProxy = proxy
  inc gGen
  gDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), FM_CLASS, "Manage Feeds",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, FM_W, FM_H, hwndParent, 0, GetModuleHandleW(nil), nil)
  runModal(hwndParent, gDlg)
  if gAccepted:
    feeds = gFeeds
    globalFilters = gGlobalFilters
    highlightKeywords = gHighlightKeywords
  result = gAccepted
