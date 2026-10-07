## Programmatic Win32 "Debug Info" window. Read-only snapshot of config file
## locations and per-feed fetch/backoff state, useful when a feed misbehaves.
## Mirrors settingsdialog.nim's approach: a plain window class with controls
## created in WM_CREATE, no dialog resource.

import winim/lean
import ./wincontrols
import ../i18n

const
  DLG_CLASS* = "DTDebug"
  WND_W     = 560
  WND_H     = 460
  MIN_W     = 320
  MIN_H     = 240

  MarginPx   = 10
  ButtonW    = 80
  ButtonH    = 28
  ButtonGapY = 10

  IDC_INFO*       = 3001
  IDC_CLOSE*      = 3003

  EM_GETLINECOUNT = 0x00BA
  EM_LINESCROLL   = 0x00B6

var gGetInfo: proc(): string {.closure.}
var gDlgHwnd: HWND
var gOnResized: proc(w, h: int) {.closure.}

proc setInfoText(hwnd: HWND) =
  ## Replaces the info box's text and scrolls to the end, so newly appended
  ## output is always in view.
  let editHwnd = GetDlgItem(hwnd, IDC_INFO)
  SetWindowTextW(editHwnd, newWideCString(gGetInfo()))
  # EM_SCROLLCARET is unreliable on an unfocused read-only edit; scroll by lines
  # instead (the control clamps to the last line).
  let lines = SendMessageW(editHwnd, EM_GETLINECOUNT, 0, 0)
  discard SendMessageW(editHwnd, EM_LINESCROLL, 0, lines)

proc refreshDebugDialog*() =
  ## Re-renders the debug window's content if it's currently open; a no-op
  ## otherwise. Called by the app after events that change what it reports
  ## (feed poll results, settings saved) so it doesn't go stale while open.
  if gDlgHwnd != 0:
    setInfoText(gDlgHwnd)

proc layoutControls(hwnd: HWND) =
  var clientRect: RECT
  discard GetClientRect(hwnd, addr clientRect)
  let width = clientRect.right - clientRect.left
  let height = clientRect.bottom - clientRect.top
  let buttonY   = height - MarginPx - ButtonH
  let editHeight  = max(buttonY - ButtonGapY - MarginPx, 0)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_INFO), 0,
    MarginPx, MarginPx, max(width - 2*MarginPx, 0), editHeight, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_CLOSE), 0,
    width - MarginPx - ButtonW, buttonY, ButtonW, ButtonH, SWP_NOZORDER)

proc debugWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                   lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or WS_VSCROLL or
            ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY),
      0, 0, 0, 0, hwnd, HMENU(IDC_INFO), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", tr("Close"),
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_CLOSE), GetModuleHandleW(nil), nil)
    applyModernStyle(hwnd)
    layoutControls(hwnd)
    setInfoText(hwnd)
    result = 0

  of WM_SIZE:
    layoutControls(hwnd)
    result = 0

  of WM_EXITSIZEMOVE:
    var windowRect: RECT
    if not gOnResized.isNil and IsZoomed(hwnd) == 0 and IsIconic(hwnd) == 0 and
       GetWindowRect(hwnd, addr windowRect) != 0:
      gOnResized(int(windowRect.right - windowRect.left), int(windowRect.bottom - windowRect.top))
    result = 0

  of WM_GETMINMAXINFO:
    let minMax = cast[ptr MINMAXINFO](lParam)
    minMax.ptMinTrackSize.x = MIN_W
    minMax.ptMinTrackSize.y = MIN_H
    result = 0

  of WM_COMMAND:
    let ctrlId = LOWORD(wParam)
    if ctrlId == IDC_CLOSE:
      DestroyWindow(hwnd)
      gDlgHwnd = 0
    result = 0

  of WM_CLOSE:
    DestroyWindow(hwnd)
    gDlgHwnd = 0
    result = 0

  of WM_DESTROY:
    gDlgHwnd = 0
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showDebugDialog*(owner: HWND, getInfo: proc(): string {.closure.},
                      w, h: int, onResized: proc(w, h: int) {.closure.}) =
  ## w/h: remembered outer size (0 = default); onResized reports a new size after the user resizes.
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  registerDialogClass(DLG_CLASS, debugWndProc)
  gGetInfo = getInfo
  gOnResized = onResized
  gDlgHwnd = CreateWindowExW(
    DWORD(0),
    DLG_CLASS,
    tr("Midashigawa Debug Info"),
    DWORD(WS_OVERLAPPEDWINDOW or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT,
    (if w >= MIN_W: w.int32 else: WND_W), (if h >= MIN_H: h.int32 else: WND_H),
    owner, 0, GetModuleHandleW(nil), nil)
  setInfoText(gDlgHwnd)  # WM_CREATE's call runs before the window is shown and doesn't scroll
