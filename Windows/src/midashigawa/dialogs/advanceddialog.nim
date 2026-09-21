## Programmatic Win32 "Advanced" window, opened from the settings dialog's
## Advanced... button. Holds the rarely-changed options. OK hands the values
## back through a callback; the settings dialog saves them with its own
## OK/Apply.

import winim/lean
import ./wincontrols

const
  DLG_CLASS = "DTAdvanced"
  WND_W     = 360
  WND_H     = 150
  IDC_TIMEOUT = 4001
  IDC_OK      = IDOK
  IDC_CANCEL  = IDCANCEL

var gDlgHwnd: HWND
var gOnOk: proc(feedTimeoutSec: int) {.closure.}
var gTimeout: int

proc advancedWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                     lParam: LPARAM): LRESULT {.stdcall.} =
  if handleThemeMsg(hwnd, msg, wParam, lParam, result): return
  case msg
  of WM_CREATE:
    let L = 16'i32; let EX = 170'i32; let R = 328'i32
    makeLabel(hwnd, "Feed timeout (sec):", L, 19, 150, 20)
    discard makeEdit(hwnd, $gTimeout, EX, 16, 80, 22, IDC_TIMEOUT)
    makeButton(hwnd, "OK",     R - 168, 62, 80, 28, IDC_OK)
    makeButton(hwnd, "Cancel", R -  80, 62, 80, 28, IDC_CANCEL)
    applyModernStyle(hwnd)
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam)
    if id == IDC_OK:
      if not gOnOk.isNil: gOnOk(max(1, getSpinInt(hwnd, IDC_TIMEOUT)))
      DestroyWindow(hwnd)
    elif id == IDC_CANCEL:
      DestroyWindow(hwnd)
    result = 0

  of WM_CLOSE:
    DestroyWindow(hwnd)
    result = 0

  of WM_DESTROY:
    gDlgHwnd = 0
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

var classRegistered = false

proc showAdvancedDialog*(owner: HWND, feedTimeoutSec: int,
                         onOk: proc(feedTimeoutSec: int) {.closure.}) =
  if gDlgHwnd != 0:
    SetForegroundWindow(gDlgHwnd)
    return
  if not classRegistered:
    var wc: WNDCLASSEXW
    wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
    wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
    wc.lpfnWndProc   = advancedWndProc
    wc.hInstance     = GetModuleHandleW(nil)
    wc.hbrBackground = cast[HBRUSH](COLOR_BTNFACE + 1)
    let wsClass      = +$DLG_CLASS
    wc.lpszClassName = wsClass
    wc.hCursor       = LoadCursorW(0, IDC_ARROW)
    discard RegisterClassExW(addr wc)
    classRegistered = true
  gTimeout = feedTimeoutSec
  gOnOk    = onOk
  # owned by the settings dialog, so it stays above it even though that is topmost
  gDlgHwnd = CreateWindowExW(
    DWORD(WS_EX_DLGMODALFRAME),
    DLG_CLASS,
    "Advanced",
    DWORD(WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_VISIBLE),
    CW_USEDEFAULT, CW_USEDEFAULT, WND_W, WND_H,
    owner, 0, GetModuleHandleW(nil), nil)
