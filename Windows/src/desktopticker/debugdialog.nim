## Programmatic Win32 "Debug Info" window. Read-only snapshot of config file
## locations and per-feed fetch/backoff state, useful when a feed misbehaves.
## Mirrors settingsdialog.nim's approach: a plain window class with controls
## created in WM_CREATE, no dialog resource.

import winim

const
  DLG_CLASS = "DTDebug"
  WND_W     = 560
  WND_H     = 460
  MIN_W     = 320
  MIN_H     = 240

  MarginPx   = 10
  ButtonW    = 80
  ButtonH    = 28
  ButtonGapY = 10
  CheckH     = 20

  IDC_INFO       = 3001
  IDC_REFRESH    = 3002
  IDC_CLOSE      = 3003
  IDC_SHOWUNTIL  = 3004
  IDC_APPLY      = 3005

  # EDIT control messages (plain EDIT, not RichEdit -- no EM_GETSCROLLPOS)
  EM_GETFIRSTVISIBLELINE = 0x00CE
  EM_LINESCROLL          = 0x00B6

var gGetInfo: proc(showUntilSuppressed: bool): string {.closure.}
var gDlgHwnd: HWND
var gShowUntilApplied: bool  ## last-applied value of the checkbox -- only
                              ## changes when Apply is pressed, so toggling
                              ## the checkbox alone doesn't affect the view.

proc getCheckBox(hwnd: HWND, id: int): bool =
  SendDlgItemMessageW(hwnd, id.int32, BM_GETCHECK, 0, 0) == BST_CHECKED

proc setInfoText(hwnd: HWND) =
  ## Replaces the info box's text while preserving the reader's scroll
  ## position -- SetWindowTextW alone snaps back to line 0, which is
  ## disruptive when this fires from a background auto-refresh while
  ## someone is reading further down.
  let editHwnd  = GetDlgItem(hwnd, IDC_INFO)
  let firstLine = SendMessageW(editHwnd, EM_GETFIRSTVISIBLELINE, 0, 0).int
  SetWindowTextW(editHwnd, newWideCString(gGetInfo(gShowUntilApplied)))
  if firstLine > 0:
    discard SendMessageW(editHwnd, EM_LINESCROLL, WPARAM(0), LPARAM(firstLine))

proc refreshDebugDialog*() =
  ## Re-renders the debug window's content if it's currently open; a no-op
  ## otherwise. Called by the app after events that change what it reports
  ## (feed poll results, settings saved) so it doesn't go stale while open.
  if gDlgHwnd != 0:
    setInfoText(gDlgHwnd)

proc layoutControls(hwnd: HWND) =
  var rc: RECT
  discard GetClientRect(hwnd, addr rc)
  let w = rc.right - rc.left
  let h = rc.bottom - rc.top
  let btnY   = h - MarginPx - ButtonH
  let checkY = btnY - ButtonGapY - CheckH
  let editH  = max(checkY - ButtonGapY - MarginPx, 0)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_INFO), 0,
    MarginPx, MarginPx, max(w - 2*MarginPx, 0), editH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_SHOWUNTIL), 0,
    MarginPx, checkY, max(w - 2*MarginPx, 0), CheckH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_REFRESH), 0,
    w - MarginPx - 3*ButtonW - 2*ButtonGapY, btnY, ButtonW, ButtonH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_APPLY), 0,
    w - MarginPx - 2*ButtonW - ButtonGapY, btnY, ButtonW, ButtonH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_CLOSE), 0,
    w - MarginPx - ButtonW, btnY, ButtonW, ButtonH, SWP_NOZORDER)

proc debugWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                   lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or WS_VSCROLL or
            ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY),
      0, 0, 0, 0, hwnd, HMENU(IDC_INFO), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", "Refresh",
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_REFRESH), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", "Apply",
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_APPLY), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", "Close",
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_CLOSE), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", "Show time until suppressed",
      DWORD(WS_CHILD or WS_VISIBLE or BS_AUTOCHECKBOX),
      0, 0, 0, 0, hwnd, HMENU(IDC_SHOWUNTIL), GetModuleHandleW(nil), nil)
    layoutControls(hwnd)
    setInfoText(hwnd)
    result = 0

  of WM_SIZE:
    layoutControls(hwnd)
    result = 0

  of WM_GETMINMAXINFO:
    let mmi = cast[ptr MINMAXINFO](lParam)
    mmi.ptMinTrackSize.x = MIN_W
    mmi.ptMinTrackSize.y = MIN_H
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_REFRESH:
      setInfoText(hwnd)
    elif id == IDC_APPLY:
      gShowUntilApplied = getCheckBox(hwnd, IDC_SHOWUNTIL)
      setInfoText(hwnd)
    elif id == IDC_CLOSE:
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

proc registerDebugClass() =
  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = debugWndProc
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
  let wsClass      = +$DLG_CLASS
  wc.lpszClassName = wsClass
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)

var classRegistered = false

proc showDebugDialog*(owner: HWND, getInfo: proc(showUntilSuppressed: bool): string {.closure.}) =
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  if not classRegistered:
    registerDebugClass()
    classRegistered = true
  gGetInfo = getInfo
  gShowUntilApplied = false # fresh checkbox starts unchecked -- keep in sync
  gDlgHwnd = CreateWindowExW(
    DWORD(0),
    DLG_CLASS,
    "DesktopTicker Debug Info",
    DWORD(WS_OVERLAPPEDWINDOW or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    owner, 0, GetModuleHandleW(nil), nil)
  discard SetWindowPos(gDlgHwnd, HWND_TOPMOST, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE)
