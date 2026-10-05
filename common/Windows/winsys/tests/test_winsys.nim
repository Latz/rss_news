import std/unittest
import winim/lean
import winsys

suite "winsys":
  test "systemUsesDark answers without raising":
    discard systemUsesDark()

  test "workAreaOf finds a work area for the desktop window":
    var area: RECT
    check workAreaOf(GetDesktopWindow(), area)
    check area.right > area.left and area.bottom > area.top

  test "registerWindowClass registers once, then reports the duplicate":
    proc proc1(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
      DefWindowProcW(hwnd, msg, wParam, lParam)
    check registerWindowClass("WinsysTestClass", proc1, UINT(CS_HREDRAW or CS_VREDRAW), icon = true)
    check not registerWindowClass("WinsysTestClass", proc1)

  test "setWindowTopmost toggles the topmost style of a window":
    let hwnd = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE), "STATIC", "winsys-test", DWORD(WS_POPUP or WS_VISIBLE), -32000, -32000, 10, 10, 0, 0, GetModuleHandleW(nil), nil)
    check hwnd != 0
    setWindowTopmost(hwnd, true)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) != 0
    setWindowTopmost(hwnd, false)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) == 0
    discard DestroyWindow(hwnd)
    trackMouseLeave(hwnd)   # a dead handle must not raise
