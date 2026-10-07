## Modal "Manage Feeds" window: a list of the configured feeds (enable
## checkbox, display name, URL, status) with Add / Edit / Delete, Test
## Selected / Test All (HTTP checks on a worker thread that update the Status
## column live) and Move Up / Move Down. Works on a copy of the feed list; OK
## hands it back, the settings dialog saves it with its own OK/Apply.

import std/[strutils, atomics]
import winim/lean
import winim/inc/commctrl
import ../config
import ../i18n
import ../fetcher
import ../opml
import ./wincontrols

const
  FM_CLASS*   = "DTFeeds"                       # window class of the Manage Feeds dialog itself
  EDIT_CLASS* = "DTFeedEdit"                    # window class of the Add/Edit-feed sub-dialog
  GLOBALFILTERS_CLASS* = "DTGlobalFilters"      # window class of the Global Filters sub-dialog
  HIGHLIGHTKEYWORDS_CLASS* = "DTHighlightKeywords" # window class of the Global Highlight Keywords sub-dialog
  FM_W = 620                                    # Manage Feeds dialog width, px
  FM_H = 440                                    # Manage Feeds dialog height, px

  FM_MarginPx    = 12'i32                       # outer margin around the dialog's content
  FM_ToolbarH    = 26'i32                       # height of a single row of toolbar buttons
  FM_PanelPad    = 7'i32                        # inside the toolbar panel, around the buttons
  FM_PanelH      = FM_ToolbarH + 2 * FM_PanelPad # total toolbar panel height (buttons + padding)
  FM_PanelFooterGapY = 16'i32                   # panel-to-OK/Cancel gap (vs. 0 list-to-panel)
  FM_BtnGapX     = 6'i32                        # horizontal gap between adjacent toolbar buttons
  FM_AddW        = 55'i32                       # "Add" button width, px
  FM_EditW       = 55'i32                       # "Edit" button width, px
  FM_DeleteW     = 65'i32                       # "Delete" button width, px
  FM_ArrowW      = 30'i32                       # Move Up / Move Down button width, px
  FM_ToolsW      = 90'i32                       # "Tools" menu button width, px
  FM_IeW         = 140'i32                      # Import/Export OPML button width, px
  FM_OkW         = 80'i32                       # "OK" button width, px
  FM_CancelW     = 88'i32                       # "Cancel" button width, px

  IDC_LIST*    = 5001                           # feed ListView control
  IDC_ADD*     = 5002                           # opens the Add-feed sub-dialog
  IDC_EDIT*    = 5003                           # opens the Edit-feed sub-dialog for the selection
  IDC_DELETE*  = 5004                           # removes the selected feed (after confirmation)
  IDC_TESTSEL* = 5005                           # runs an HTTP check on the selected feed(s)
  IDC_TESTALL* = 5006                           # runs an HTTP check on every feed
  IDC_UP*      = 5007                           # moves the selected feed up in the list
  IDC_DOWN*    = 5008                           # moves the selected feed down in the list
  IDC_GLOBALFILTERS* = 5009                     # opens the Global Filters sub-dialog
  IDC_HIGHLIGHTKEYWORDS* = 5010                 # opens the Global Highlight Keywords sub-dialog
  IDC_IMPORTOPML* = 5011                        # imports feeds from an OPML file
  IDC_EXPORTOPML* = 5012                        # exports the feed list as an OPML file
  IDC_TOOLSMENU* = 5013                         # dropdown holding the OPML import/export commands
  IDC_IEMENU*    = 5014                         # dropdown holding Global Filters/Highlight commands
  IDC_TOOLBARPANEL* = 5015                      # static panel that groups the toolbar buttons
  IDC_OK*      = IDOK                           # standard OK button, accepts gFeeds
  IDC_CANCEL*  = IDCANCEL                       # standard Cancel button, discards changes

  IDC_URL*     = 5101                           # feed URL edit field (Add/Edit sub-dialog)
  IDC_NAME*    = 5102                           # custom display-name edit field
  IDC_EXCLUDE* = 5103                           # per-feed exclude-keywords edit field
  IDC_GLOBALFILTERS_TEXT* = 5104                # multi-line text box in the Global Filters dialog
  IDC_HIGHLIGHT* = 5105                         # per-feed highlight-keywords edit field
  IDC_HIGHLIGHTKEYWORDS_TEXT* = 5106            # multi-line text box in the Highlight Keywords dialog
  IDC_REFRESHOVERRIDE* = 5107                   # per-feed refresh-interval override edit field
  IDC_MINITEMSOVERRIDE* = 5108                  # per-feed min-headlines override edit field

  WM_TESTDONE  = WM_APP + 21                    # posted by a worker thread when a feed test finishes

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
  ## Test Selected/Test All aren't real controls any more (they live in the
  ## Tools menu, greyed there at open time instead) -- only the toolbar
  ## buttons need their enabled state kept in sync with the selection.
  let selectedIndex = selectedRow(hwnd)
  let hasSelection = selectedIndex >= 0
  proc setEnabled(id: int, enable: bool) = discard EnableWindow(GetDlgItem(hwnd, id.int32), if enable: TRUE else: FALSE)
  setEnabled IDC_EDIT, hasSelection
  setEnabled IDC_DELETE, hasSelection
  setEnabled IDC_UP, hasSelection and selectedIndex > 0
  setEnabled IDC_DOWN, hasSelection and selectedIndex < gFeeds.len - 1

proc fillList(hwnd: HWND, select = -1) =
  ## Rebuilds the rows from the working list (keeping/putting the selection).
  let list = listView(hwnd)
  discard SendMessageW(list, WM_SETREDRAW, WPARAM(0), 0) # avoid the delete/rebuild flicker
  discard SendMessageW(list, LVM_DELETEALLITEMS, 0, 0)
  for idx, feed in gFeeds:
    var item: LVITEMW
    item.mask = LVIF_TEXT
    item.iItem = int32(idx)
    let empty = newWideCString("")
    item.pszText = cast[LPWSTR](unsafeAddr empty[0])
    discard SendMessageW(list, LVM_INSERTITEMW, 0, cast[LPARAM](addr item))
    setChecked(hwnd, idx, feed.enabled)
    cellText(idx, 1, displayName(feed), hwnd)
    cellText(idx, 2, feed.url, hwnd)
    cellText(idx, 3, displayStatus(feed.lastStatus), hwnd)
  if select >= 0 and select < gFeeds.len:
    var item: LVITEMW
    item.stateMask = LVIS_SELECTED or LVIS_FOCUSED
    item.state     = LVIS_SELECTED or LVIS_FOCUSED
    discard SendMessageW(list, LVM_SETITEMSTATE, WPARAM(select), cast[LPARAM](addr item))
    discard SendMessageW(list, LVM_ENSUREVISIBLE, WPARAM(select), 0)
    discard SetFocus(list)
  discard SendMessageW(list, WM_SETREDRAW, WPARAM(1), 0)
  discard InvalidateRect(list, nil, TRUE)
  updateButtons(hwnd)

# ── Add / Edit sub-dialog ────────────────────────────────────────────────────

var
  gEdDlg: HWND
  gEdUrl, gEdName, gEdExclude, gEdHighlight: string
  gEdRefreshOverride, gEdMinItems: int
  gEdAccepted: bool

proc editWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    makeLabel(hwnd, tr("Feed URL:"), 16, 16, 380, 18)
    discard makeEdit(hwnd, gEdUrl, 16, 36, 428, 22, IDC_URL)
    makeLabel(hwnd, tr("Display name (optional):"), 16, 70, 380, 18)
    discard makeEdit(hwnd, gEdName, 16, 90, 428, 22, IDC_NAME)
    makeLabel(hwnd, tr("Empty: the feed's own title is used as the headline prefix."), 16, 118, 428, 18)
    makeLabel(hwnd, tr("Exclude keywords (comma-separated, this feed only):"), 16, 148, 428, 18)
    discard makeEdit(hwnd, gEdExclude, 16, 168, 428, 22, IDC_EXCLUDE)
    makeLabel(hwnd, tr("Highlight keywords (comma-separated, this feed only):"), 16, 200, 428, 18)
    discard makeEdit(hwnd, gEdHighlight, 16, 220, 428, 22, IDC_HIGHLIGHT)
    makeLabel(hwnd, tr("Refresh interval override (minutes, blank = use global):"), 16, 252, 428, 18)
    let overrideText = if gEdRefreshOverride > 0: $gEdRefreshOverride else: ""
    discard makeEdit(hwnd, overrideText, 16, 272, 100, 22, IDC_REFRESHOVERRIDE)
    makeLabel(hwnd, tr("Min headlines override (always kept, blank = use global):"), 16, 304, 428, 18)
    let minItemsText = if gEdMinItems > 0: $gEdMinItems else: ""
    discard makeEdit(hwnd, minItemsText, 16, 324, 100, 22, IDC_MINITEMSOVERRIDE)
    makeButton(hwnd, tr("OK"),     276, 364, 80, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"), 364, 364, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    discard SetFocus(GetDlgItem(hwnd, IDC_URL))
    result = 0
  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_OK:
      let url = normalizeFeedUrl(getEditTextW(hwnd, IDC_URL))
      if not isFeedUrl(url):
        discard MessageBoxW(hwnd, tr("Please enter an http:// or https:// feed URL."),
                            tr("Feed URL"), MB_OK or MB_ICONWARNING)
        discard SetFocus(GetDlgItem(hwnd, IDC_URL))
      else:
        gEdUrl = url
        gEdName = getEditTextW(hwnd, IDC_NAME).strip()
        gEdExclude = getEditTextW(hwnd, IDC_EXCLUDE).strip()
        gEdHighlight = getEditTextW(hwnd, IDC_HIGHLIGHT).strip()
        gEdRefreshOverride = max(0, getSpinInt(hwnd, IDC_REFRESHOVERRIDE))
        gEdMinItems = max(0, getSpinInt(hwnd, IDC_MINITEMSOVERRIDE))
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
                        refreshOverride, minItemsOverride: var int): bool =
  registerDialogClass(EDIT_CLASS, editWndProc)
  gEdUrl = url; gEdName = name; gEdExclude = exclude; gEdHighlight = highlight
  gEdRefreshOverride = refreshOverride; gEdMinItems = minItemsOverride; gEdAccepted = false
  gEdDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), EDIT_CLASS, title,
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, 476, 444, owner, 0, GetModuleHandleW(nil), nil)
  runModal(owner, gEdDlg)
  if gEdAccepted:
    url = gEdUrl; name = gEdName; exclude = gEdExclude; highlight = gEdHighlight
    refreshOverride = gEdRefreshOverride
    minItemsOverride = gEdMinItems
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
    makeLabel(hwnd, tr("One keyword per line or comma-separated:"), 16, 16, 428, 18)
    discard makeEdit(hwnd, gGfText, 16, 36, 428, 160, IDC_GLOBALFILTERS_TEXT, multiline = true)
    makeButton(hwnd, tr("OK"),     276, 208, 80, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"), 364, 208, 80, 28, IDC_CANCEL)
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
  gGfDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), GLOBALFILTERS_CLASS, tr("Global Filters"),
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
    makeLabel(hwnd, tr("One keyword per line or comma-separated:"), 16, 16, 428, 18)
    discard makeEdit(hwnd, gHkText, 16, 36, 428, 160, IDC_HIGHLIGHTKEYWORDS_TEXT, multiline = true)
    makeButton(hwnd, tr("OK"),     276, 208, 80, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"), 364, 208, 80, 28, IDC_CANCEL)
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
  gHkDlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), HIGHLIGHTKEYWORDS_CLASS, tr("Highlight Keywords"),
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
      cellText(idx, 3, displayStatus(gFeeds[idx].lastStatus), hwnd)
  updateButtons(hwnd)
  createThread(gTestThread, testWorker, TestArgs(urls: urls, gen: gGen, hwnd: hwnd,
    timeoutSec: gTimeoutSec, userAgent: gUserAgent, proxy: gProxy))

var pickFile*: proc(save: bool): string {.nimcall.}   # test seam: replaces the common file dialog

proc fileDialog(hwnd: HWND, save: bool): string =
  ## Export (save) / import (open) file picker for *.opml; "" when cancelled.
  if not pickFile.isNil: return pickFile(save)
  pickFileDialog(hwnd, save, tr("OPML files (*.opml)"), "*.opml", "midashigawa-feeds.opml", "opml")

proc doImportOpml(hwnd: HWND) =
  let path = fileDialog(hwnd, false)
  if path.len == 0: return
  if not isOpmlFile(path):
    discard MessageBoxW(hwnd, tr("This is not an OPML file."), tr("Import OPML"), MB_OK or MB_ICONWARNING)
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
  var summary = trn("{0} feed imported", "{0} feeds imported", added)
  if skipped > 0: summary.add(" " & trf("({0} already present)", skipped))
  discard MessageBoxW(hwnd, summary & ".", tr("Import OPML"), MB_OK or MB_ICONINFORMATION)

proc doExportOpml(hwnd: HWND) =
  syncChecks(hwnd)
  let path = fileDialog(hwnd, true)
  if path.len == 0: return
  try:
    saveOpmlFile(gFeeds, path)
  except CatchableError as err:
    discard MessageBoxW(hwnd, newWideCString(trf("Could not write the file:\n{0}", err.msg)),
                        tr("Export OPML"), MB_OK or MB_ICONERROR)

proc showButtonMenu(hwnd: HWND, buttonId: int, menu: HMENU) =
  ## Drops `menu` below the toolbar button `buttonId`; the chosen item (if
  ## any) arrives back as an ordinary WM_COMMAND, same as the same ID would
  ## if it were still a plain button -- see feedManagerWndProc's WM_COMMAND,
  ## which doesn't care where an ID came from.
  var btnRect: RECT
  discard GetWindowRect(GetDlgItem(hwnd, buttonId.int32), addr btnRect)
  discard SetForegroundWindow(hwnd)
  discard TrackPopupMenu(menu, TPM_LEFTALIGN, btnRect.left, btnRect.bottom, 0, hwnd, nil)
  discard DestroyMenu(menu)
  discard PostMessageW(hwnd, WM_NULL, 0, 0)   # nudges the loop to dispatch the posted command promptly

proc showToolsMenu(hwnd: HWND) =
  let hasSelection = selectedRow(hwnd) >= 0
  let testsIdle = not gTestRunning.load()
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, UINT(if hasSelection and testsIdle: MF_STRING else: MF_STRING or MF_GRAYED),
                      UINT_PTR(IDC_TESTSEL), tr("Test Selected"))
  discard AppendMenuW(menu, UINT(if gFeeds.len > 0 and testsIdle: MF_STRING else: MF_STRING or MF_GRAYED),
                      UINT_PTR(IDC_TESTALL), tr("Test All"))
  discard AppendMenuW(menu, MF_SEPARATOR, 0, "")
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_GLOBALFILTERS), tr("Global Filters..."))
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_HIGHLIGHTKEYWORDS), tr("Highlight Keywords..."))
  showButtonMenu(hwnd, IDC_TOOLSMENU, menu)

proc showImportExportMenu(hwnd: HWND) =
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_IMPORTOPML), tr("Import OPML..."))
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_EXPORTOPML), tr("Export OPML..."))
  showButtonMenu(hwnd, IDC_IEMENU, menu)

proc editSelected(hwnd: HWND) =
  let selectedIndex = selectedRow(hwnd)
  if selectedIndex < 0: return
  syncChecks(hwnd)
  var url = gFeeds[selectedIndex].url
  var name = gFeeds[selectedIndex].customName
  var exclude = joinKeywords(gFeeds[selectedIndex].excludeTitles)
  var highlight = joinKeywords(gFeeds[selectedIndex].highlightTitles)
  var refreshOverride = gFeeds[selectedIndex].refreshIntervalMinutes
  var minItemsOverride = gFeeds[selectedIndex].minItemsPerFeed
  if not showFeedEditDialog(hwnd, tr("Edit Feed"), url, name, exclude, highlight, refreshOverride, minItemsOverride): return
  if url != gFeeds[selectedIndex].url:
    gFeeds[selectedIndex].url = url
    gFeeds[selectedIndex].title = ""
    gFeeds[selectedIndex].lastStatus = "Untested"
  gFeeds[selectedIndex].customName = name
  gFeeds[selectedIndex].excludeTitles = parseKeywords(exclude)
  gFeeds[selectedIndex].highlightTitles = parseKeywords(highlight)
  gFeeds[selectedIndex].refreshIntervalMinutes = refreshOverride
  gFeeds[selectedIndex].minItemsPerFeed = minItemsOverride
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

proc listItemCustomDraw(lParam: LPARAM): LRESULT =
  ## Always paint a selected row with the active-highlight colours, even
  ## while the list has lost keyboard focus to a toolbar button (Move
  ## Up/Down etc.) -- otherwise the selection briefly looks like it
  ## vanished, since the default unfocused-selection colour is barely
  ## distinguishable from the background.
  let customDraw = cast[LPNMLVCUSTOMDRAW](lParam)
  if customDraw.nmcd.dwDrawStage == CDDS_PREPAINT: return CDRF_NOTIFYITEMDRAW
  if customDraw.nmcd.dwDrawStage == CDDS_ITEMPREPAINT:
    # nmcd.uItemState isn't reliable here -- ask the list directly instead.
    let state = SendMessageW(customDraw.nmcd.hdr.hwndFrom, LVM_GETITEMSTATE,
                              WPARAM(customDraw.nmcd.dwItemSpec), LPARAM(LVIS_SELECTED))
    if (state and LVIS_SELECTED) != 0:
      customDraw.clrTextBk = COLORREF(GetSysColor(COLOR_HIGHLIGHT))
      customDraw.clrText   = COLORREF(GetSysColor(COLOR_HIGHLIGHTTEXT))
      return CDRF_NEWFONT
  CDRF_DODEFAULT

proc showRowContextMenu(list: HWND, x, y: int32) =
  ## `x, y` are screen coordinates, or (-1, -1) for a keyboard-invoked menu
  ## (Shift+F10 / the Menu key) -- then the already-selected row is the
  ## target, anchored at its own rect instead of a click point. For a real
  ## right-click, hit-test to find and select the row actually clicked.
  let parent = GetParent(list)
  var screenX = x
  var screenY = y
  if x == -1 and y == -1:
    let sel = SendMessageW(list, LVM_GETNEXTITEM, WPARAM(-1), LPARAM(LVNI_SELECTED)).int
    if sel < 0: return
    var rect: RECT
    discard ListView_GetItemRect(list, int32(sel), addr rect, LVIR_BOUNDS)
    var pt = POINT(x: rect.left, y: rect.bottom)
    discard ClientToScreen(list, addr pt)
    screenX = pt.x; screenY = pt.y
  else:
    var pt = POINT(x: x, y: y)
    discard ScreenToClient(list, addr pt)
    var hit: LVHITTESTINFO
    hit.pt = pt
    let row = ListView_HitTest(list, addr hit)
    if row < 0: return
    var item: LVITEMW
    item.stateMask = LVIS_SELECTED or LVIS_FOCUSED
    item.state     = LVIS_SELECTED or LVIS_FOCUSED
    discard SendMessageW(list, LVM_SETITEMSTATE, WPARAM(row), cast[LPARAM](addr item))
  let menu = CreatePopupMenu()
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_EDIT), tr("Edit..."))
  discard AppendMenuW(menu, MF_STRING, UINT_PTR(IDC_DELETE), tr("Delete"))
  discard SetForegroundWindow(parent)
  discard TrackPopupMenu(menu, TPM_RIGHTBUTTON, screenX, screenY, 0, parent, nil)
  discard DestroyMenu(menu)
  discard PostMessageW(parent, WM_NULL, 0, 0)

proc listSubclassProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM,
                      idSubclass: UINT_PTR, refData: DWORD_PTR): LRESULT {.stdcall.} =
  # the header reports its custom-draw stages to its parent, the list view
  if msg == WM_NOTIFY and darkThemeActive():
    let notifyHeader = cast[ptr NMHDR](lParam)
    if notifyHeader.code == UINT(NM_CUSTOMDRAW) and notifyHeader.hwndFrom == HWND(SendMessageW(hwnd, 0x101F, 0, 0)):
      return headerCustomDraw(lParam, notifyHeader.hwndFrom)
  if msg == WM_CONTEXTMENU:
    showRowContextMenu(hwnd, GET_X_LPARAM(lParam).int32, GET_Y_LPARAM(lParam).int32)
    return 0
  if msg == WM_KEYDOWN and wParam == WPARAM(VK_DELETE):
    discard SendMessageW(GetParent(hwnd), WM_COMMAND, WPARAM(IDC_DELETE), 0)
    return 0
  DefSubclassProc(hwnd, msg, wParam, lParam)

proc feedManagerWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    # list on top, directly attached (no gap) to a bordered toolbar panel
    # (management | reorder | bundled menus) below it, then OK/Cancel
    let footerY = FM_H - FM_MarginPx - 28
    let panelY = footerY - FM_PanelFooterGapY - FM_PanelH
    let listY = FM_MarginPx
    let listW = FM_W - 2 * FM_MarginPx
    let listH = panelY - listY
    let list = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "SysListView32", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_TABSTOP or LVS_REPORT or LVS_SINGLESEL or LVS_SHOWSELALWAYS),
      FM_MarginPx, listY, listW, listH, hwnd, HMENU(IDC_LIST), GetModuleHandleW(nil), nil)
    discard SendMessageW(list, LVM_SETEXTENDEDLISTVIEWSTYLE, 0,
      LPARAM(LVS_EX_CHECKBOXES or LVS_EX_FULLROWSELECT or LVS_EX_DOUBLEBUFFER))
    var col = 0'i32
    for (title, colWidth) in [(tr("Enabled"), 64'i32), (tr("Display Name"), 150'i32), (tr("URL"), 260'i32), (tr("Status"), 110'i32)]:
      let wideTitle = newWideCString(title)
      var colInfo: LVCOLUMNW
      colInfo.mask    = LVCF_TEXT or LVCF_WIDTH
      colInfo.cx      = colWidth
      colInfo.pszText = cast[LPWSTR](unsafeAddr wideTitle[0])
      discard SendMessageW(list, LVM_INSERTCOLUMNW, WPARAM(col), cast[LPARAM](addr colInfo))
      inc col

    # an empty, headerless, row-less SysListView32 -- not a real list, just a
    # background panel for the toolbar buttons. Same control class as the
    # feed list above, so it goes through the exact same theming path
    # (setChildTheme/darkListColors) and its border and fill are guaranteed
    # to match pixel-for-pixel, in both light and dark mode, without having
    # to reverse-engineer and duplicate the ListView's own themed rendering.
    let panel = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "SysListView32", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_CLIPSIBLINGS or LVS_REPORT or LVS_NOCOLUMNHEADER),
      FM_MarginPx, panelY, listW, FM_PanelH, hwnd, HMENU(IDC_TOOLBARPANEL), GetModuleHandleW(nil), nil)
    darkListColors(panel)
    let toolbarY = panelY + FM_PanelPad
    # three related-action clusters (manage / reorder / menus): tight gap
    # within a group, a bigger gap between groups -- spread evenly across
    # the panel's inner width, instead of fixed gaps
    let toolbarGroups = @[
      @[(tr("Add"), FM_AddW, IDC_ADD), (tr("Edit"), FM_EditW, IDC_EDIT), (tr("Delete"), FM_DeleteW, IDC_DELETE)],
      @[("▲", FM_ArrowW, IDC_UP), ("▼", FM_ArrowW, IDC_DOWN)],
      @[(tr("Tools") & " ▾", FM_ToolsW, IDC_TOOLSMENU), (tr("Import / Export") & " ▾", FM_IeW, IDC_IEMENU)]]
    var buttonsW = 0'i32
    var innerGaps = 0'i32
    for group in toolbarGroups:
      for (_, w, _) in group: buttonsW += w
      innerGaps += int32(group.len - 1)
    let groupGap = (listW - 2 * FM_PanelPad - buttonsW - innerGaps * FM_BtnGapX) div int32(toolbarGroups.len - 1)
    var x = FM_MarginPx + FM_PanelPad
    for groupIdx, group in toolbarGroups:
      for btnIdx, (label, w, id) in group:
        makeButton(hwnd, label, x, toolbarY, w, FM_ToolbarH, id.int32)
        x += w + (if btnIdx < group.len - 1: FM_BtnGapX else: 0)
      if groupIdx < toolbarGroups.len - 1: x += groupGap

    let cancelX = FM_W - FM_MarginPx - FM_CancelW
    let okX = cancelX - FM_BtnGapX - FM_OkW
    makeButton(hwnd, tr("OK"),     okX,     footerY, FM_OkW, 28, IDC_OK)
    makeButton(hwnd, tr("Cancel"), cancelX, footerY, FM_CancelW, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    # applyModernStyle's SetWindowTheme(panel, ...) pass re-inserts the panel
    # at the top of the sibling Z-order as a side effect, silently covering
    # the toolbar buttons and eating their clicks (confirmed via
    # WindowFromPoint) even though they still paint on top visually -- push
    # it back behind everything else, now that no further theming will touch it.
    # (WS_CLIPSIBLINGS on the panel and the buttons keeps this fix from being
    # undone by the panel's own later repaints, e.g. on focus changes.)
    discard SetWindowPos(panel, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)
    darkListColors(list)
    discard SetWindowSubclass(list, listSubclassProc, 1, 0)
    discard EnumChildWindows(hwnd, addTabStops, 0)
    fillList(hwnd, if gFeeds.len > 0: 0 else: -1)
    result = 0

  of WM_NOTIFY:
    let notifyHeader = cast[ptr NMHDR](lParam)
    if notifyHeader.idFrom == UINT_PTR(IDC_LIST):
      if notifyHeader.code == UINT(LVN_ITEMCHANGED): updateButtons(hwnd)
      elif notifyHeader.code == UINT(NM_DBLCLK): editSelected(hwnd)
      elif notifyHeader.code == UINT(NM_CUSTOMDRAW): return listItemCustomDraw(lParam)
    result = 0

  of WM_TESTDONE:
    while true:
      let testResult = gTestChan.tryRecv()
      if not testResult.dataAvailable: break
      if testResult.msg.gen != gGen: continue
      for idx in 0 ..< gFeeds.len:
        if gFeeds[idx].url == testResult.msg.url:
          gFeeds[idx].lastStatus = testResult.msg.status
          cellText(idx, 3, displayStatus(testResult.msg.status), hwnd)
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
      var minItemsOverride = 0
      if showFeedEditDialog(hwnd, tr("Add Feed"), url, name, exclude, highlight, refreshOverride, minItemsOverride):
        var isDuplicate = false
        for feed in gFeeds:
          if feed.url == url: isDuplicate = true
        if isDuplicate:
          discard MessageBoxW(hwnd, tr("This feed is already in the list."), tr("Add Feed"), MB_OK or MB_ICONINFORMATION)
        else:
          gFeeds.add(newFeed(url, name))
          gFeeds[^1].excludeTitles = parseKeywords(exclude)
          gFeeds[^1].highlightTitles = parseKeywords(highlight)
          gFeeds[^1].refreshIntervalMinutes = refreshOverride
          gFeeds[^1].minItemsPerFeed = minItemsOverride
          fillList(hwnd, gFeeds.len - 1)
    of IDC_EDIT: editSelected(hwnd)
    of IDC_DELETE:
      let selectedIndex = selectedRow(hwnd)
      if selectedIndex >= 0:
        let prompt = trf("Delete \"{0}\"?", displayName(gFeeds[selectedIndex]))
        if MessageBoxW(hwnd, prompt, tr("Delete Feed"), MB_YESNO or MB_ICONWARNING) == IDYES:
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
    of IDC_TOOLSMENU: showToolsMenu(hwnd)
    of IDC_IEMENU: showImportExportMenu(hwnd)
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
  # FM_W/FM_H (and every layout calculation in WM_CREATE) are client-area
  # sizes; CreateWindowExW's w/h are OUTER sizes including the title bar and
  # borders, so without this the bottom of the content (the OK/Cancel row)
  # ends up below the actual client rect and gets clipped.
  const dlgStyle = DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE)
  const dlgExStyle = DWORD(WS_EX_DLGMODALFRAME)
  var windowRect = RECT(left: 0, top: 0, right: FM_W, bottom: FM_H)
  discard AdjustWindowRectEx(addr windowRect, dlgStyle, FALSE, dlgExStyle)
  gDlg = CreateWindowExW(dlgExStyle, FM_CLASS, tr("Manage Feeds"), dlgStyle,
    CW_USEDEFAULT, CW_USEDEFAULT, windowRect.right - windowRect.left, windowRect.bottom - windowRect.top,
    hwndParent, 0, GetModuleHandleW(nil), nil)
  runModal(hwndParent, gDlg)
  if gAccepted:
    feeds = gFeeds
    globalFilters = gGlobalFilters
    highlightKeywords = gHighlightKeywords
  result = gAccepted
