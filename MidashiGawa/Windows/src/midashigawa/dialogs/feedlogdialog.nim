## Programmatic Win32 "Feed Log" window: a live, timestamped event log (feed
## updates, see feedlog.nim). Non-modal; remembers its size and position.
## Same approach as debugdialog.nim: plain window class, controls in WM_CREATE.

import winim/lean
import ./wincontrols
import ../feedlog
import ../i18n

const
  DLG_CLASS* = "DTFeedLog"
  WND_W     = 640
  WND_H     = 420
  MIN_W     = 320
  MIN_H     = 200

  MarginPx   = 10
  ButtonW    = 80
  ButtonH    = 28
  ButtonGapY = 10

  IDC_LOG   = 3101
  IDC_CLEAR = 3102
  IDC_CLOSE = 3103

  EM_GETLINECOUNT = 0x00BA
  EM_LINESCROLL   = 0x00B6

type GeomCallback* = proc(x, y, w, h: int) {.closure.}

var
  gDlgHwnd: HWND
  gOnGeom: GeomCallback

  feedLogOpener*: proc(owner: HWND) {.closure.}
    ## Set by the app: opens the window with the saved geometry (and saves
    ## changes); lets the settings dialogs open it without knowing the Config.

proc setLogText(hwnd: HWND) =
  ## Replaces the text and scrolls to the end so new lines are in view.
  let editHwnd = GetDlgItem(hwnd, IDC_LOG)
  SetWindowTextW(editHwnd, newWideCString(getLogText()))
  let lines = SendMessageW(editHwnd, EM_GETLINECOUNT, 0, 0)
  discard SendMessageW(editHwnd, EM_LINESCROLL, 0, lines)

proc refreshFeedLogDialog*() =
  ## Re-renders the window if it is open; a no-op otherwise.
  if gDlgHwnd != 0:
    setLogText(gDlgHwnd)

proc layoutControls(hwnd: HWND) =
  var clientRect: RECT
  discard GetClientRect(hwnd, addr clientRect)
  let width = clientRect.right - clientRect.left
  let height = clientRect.bottom - clientRect.top
  let buttonY = height - MarginPx - ButtonH
  discard SetWindowPos(GetDlgItem(hwnd, IDC_LOG), 0,
    MarginPx, MarginPx, max(width - 2*MarginPx, 0),
    max(buttonY - ButtonGapY - MarginPx, 0), SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_CLOSE), 0,
    width - MarginPx - ButtonW, buttonY, ButtonW, ButtonH, SWP_NOZORDER)
  discard SetWindowPos(GetDlgItem(hwnd, IDC_CLEAR), 0,
    width - 2*MarginPx - 2*ButtonW, buttonY, ButtonW, ButtonH, SWP_NOZORDER)

proc closeWindow(hwnd: HWND) =
  DestroyWindow(hwnd)
  gDlgHwnd = 0

proc feedLogWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                    lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    discard CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", "",
      DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or WS_VSCROLL or
            ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY),
      0, 0, 0, 0, hwnd, HMENU(IDC_LOG), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", tr("Clear"),
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_CLEAR), GetModuleHandleW(nil), nil)
    discard CreateWindowExW(DWORD(0), "BUTTON", tr("Close"),
      DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
      0, 0, 0, 0, hwnd, HMENU(IDC_CLOSE), GetModuleHandleW(nil), nil)
    applyModernStyle(hwnd)
    layoutControls(hwnd)
    setLogText(hwnd)
    result = 0

  of WM_SIZE:
    layoutControls(hwnd)
    result = 0

  of WM_EXITSIZEMOVE:
    var windowRect: RECT
    if not gOnGeom.isNil and IsZoomed(hwnd) == 0 and IsIconic(hwnd) == 0 and
       GetWindowRect(hwnd, addr windowRect) != 0:
      gOnGeom(int(windowRect.left), int(windowRect.top),
              int(windowRect.right - windowRect.left),
              int(windowRect.bottom - windowRect.top))
    result = 0

  of WM_GETMINMAXINFO:
    let minMax = cast[ptr MINMAXINFO](lParam)
    minMax.ptMinTrackSize.x = MIN_W
    minMax.ptMinTrackSize.y = MIN_H
    result = 0

  of WM_COMMAND:
    case LOWORD(wParam)
    of IDC_CLEAR:
      clearLog()
      setLogText(hwnd)
    of IDC_CLOSE:
      closeWindow(hwnd)
    else: discard
    result = 0

  of WM_CLOSE:
    closeWindow(hwnd)
    result = 0

  of WM_DESTROY:
    gDlgHwnd = 0
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showFeedLogDialog*(owner: HWND, x, y, w, h: int, onGeom: GeomCallback) =
  ## x/y/w/h: remembered outer rect (w or h below the minimum = never placed,
  ## use defaults). onGeom reports the new rect after the user moves/resizes.
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  registerDialogClass(DLG_CLASS, feedLogWndProc)
  gOnGeom = onGeom
  var posX = CW_USEDEFAULT
  var posY = CW_USEDEFAULT
  var sizeW = int32(WND_W)
  var sizeH = int32(WND_H)
  if w >= MIN_W and h >= MIN_H:
    sizeW = int32(w); sizeH = int32(h)
    # restore the position only if its title bar is still on a connected monitor
    let probe = POINT(x: int32(x + 40), y: int32(y + 10))
    if MonitorFromPoint(probe, MONITOR_DEFAULTTONULL) != 0:
      posX = int32(x); posY = int32(y)
  gDlgHwnd = CreateWindowExW(
    DWORD(0), DLG_CLASS, tr("Midashigawa Feed Log"),
    DWORD(WS_OVERLAPPEDWINDOW or WS_VISIBLE),
    posX, posY, sizeW, sizeH,
    owner, 0, GetModuleHandleW(nil), nil)
  setLogText(gDlgHwnd)  # WM_CREATE's call runs before the window is shown and doesn't scroll
