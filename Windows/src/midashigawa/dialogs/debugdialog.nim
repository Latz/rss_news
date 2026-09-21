## Programmatic Win32 "Debug Info" window. Read-only snapshot of config file
## locations and per-feed fetch/backoff state, useful when a feed misbehaves.
## Mirrors settingsdialog.nim's approach: a plain window class with controls
## created in WM_CREATE, no dialog resource.

import winim/lean
import ./wincontrols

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

  IDC_INFO       = 3001
  IDC_CLOSE      = 3003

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
  var rc: RECT
  discard GetClientRect(hwnd, addr rc)
  let w = rc.right - rc.left
  let h = rc.bottom - rc.top
  let btnY   = h - MarginPx - ButtonH
  let editH  = max(btnY - ButtonGapY - MarginPx, 0)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_INFO), 0,
    MarginPx, MarginPx, max(w - 2*MarginPx, 0), editH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_CLOSE), 0,
    w - MarginPx - ButtonW, btnY, ButtonW, ButtonH, SWP_NOZORDER)

proc debugWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                   lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or WS_VSCROLL or
            ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY),
      0, 0, 0, 0, hwnd, HMENU(IDC_INFO), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", "Close",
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
    var rc: RECT
    if not gOnResized.isNil and IsZoomed(hwnd) == 0 and IsIconic(hwnd) == 0 and
       GetWindowRect(hwnd, addr rc) != 0:
      gOnResized(int(rc.right - rc.left), int(rc.bottom - rc.top))
    result = 0

  of WM_GETMINMAXINFO:
    let mmi = cast[ptr MINMAXINFO](lParam)
    mmi.ptMinTrackSize.x = MIN_W
    mmi.ptMinTrackSize.y = MIN_H
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_CLOSE:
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

proc showDebugDialog*(owner: HWND, getInfo: proc(): string {.closure.},
                      w, h: int, onResized: proc(w, h: int) {.closure.}) =
  ## w/h: remembered outer size (0 = default); onResized reports a new size after the user resizes.
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  if not classRegistered:
    registerDebugClass()
    classRegistered = true
  gGetInfo = getInfo
  gOnResized = onResized
  gDlgHwnd = CreateWindowExW(
    DWORD(0),
    DLG_CLASS,
    "Midashigawa Debug Info",
    DWORD(WS_OVERLAPPEDWINDOW or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT,
    (if w >= MIN_W: w.int32 else: WND_W), (if h >= MIN_H: h.int32 else: WND_H),
    owner, 0, GetModuleHandleW(nil), nil)
  setInfoText(gDlgHwnd)  # WM_CREATE's call runs before the window is shown and doesn't scroll
  discard SetWindowPos(gDlgHwnd, HWND_TOPMOST, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE)
