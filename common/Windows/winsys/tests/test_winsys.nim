import std/[os, strutils]
import unittest2
import winim/lean
import winsys

var lastMessage {.threadvar.}: UINT

proc recordProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  if msg == UINT(WmFetchDone): lastMessage = msg
  DefWindowProcW(hwnd, msg, wParam, lParam)

proc readDarkFromRegistry(): bool =
  var flag: DWORD = 1
  var size: DWORD = 4
  RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
               "AppsUseLightTheme", RRF_RT_REG_DWORD, nil, addr flag, addr size) == 0 and flag == 0

suite "winsys":
  test "systemUsesDark matches the registry value":
    check systemUsesDark() == readDarkFromRegistry()

  test "workAreaOf finds a work area for the desktop window":
    var area: RECT
    check workAreaOf(GetDesktopWindow(), area)
    check area.right > area.left and area.bottom > area.top

  test "registerWindowClass accepts a duplicate registration":
    check registerWindowClass("WinsysTestClass", recordProc, UINT(CS_HREDRAW or CS_VREDRAW), icon = true)
    check registerWindowClass("WinsysTestClass", recordProc)
    discard UnregisterClassW("WinsysTestClass", GetModuleHandleW(nil))

  test "registerWindowClass reports a real failure":
    check not registerWindowClass("", recordProc)   # an empty class name is invalid

  test "wakeWindow posts WmFetchDone to the window":
    check registerWindowClass("WinsysWakeClass", recordProc)
    let hwnd = CreateWindowExW(0, "WinsysWakeClass", "winsys-wake", 0, 0, 0, 0, 0, HWND_MESSAGE, 0, GetModuleHandleW(nil), nil)
    check hwnd != 0
    lastMessage = 0
    wakeWindow(int(hwnd))
    var msg: MSG
    check PeekMessageW(addr msg, hwnd, 0, 0, PM_REMOVE) != 0
    check msg.message == UINT(WmFetchDone)
    discard DestroyWindow(hwnd)
    wakeWindow(int(hwnd))   # a dead handle must not raise
    discard UnregisterClassW("WinsysWakeClass", GetModuleHandleW(nil))

  test "setWindowTopmost toggles the topmost style of a window":
    let hwnd = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE), "STATIC", "winsys-test", DWORD(WS_POPUP or WS_VISIBLE), -32000, -32000, 10, 10, 0, 0, GetModuleHandleW(nil), nil)
    check hwnd != 0
    setWindowTopmost(hwnd, true)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) != 0
    setWindowTopmost(hwnd, false)
    check (GetWindowLongW(hwnd, GWL_EXSTYLE) and WS_EX_TOPMOST) == 0
    discard DestroyWindow(hwnd)
    trackMouseLeave(hwnd)   # a dead handle must not raise

suite "winsys secrets (DPAPI)":
  test "a secret round-trips and is not readable in the stored form":
    let stored = protectSecret("sk-test-123")
    check stored.startsWith("dpapi:") and "sk-test-123" notin stored
    check unprotectSecret(stored) == "sk-test-123"
    check protectSecret(stored) == stored   # already protected: not wrapped twice

  test "empty, old plain-text and unreadable values":
    check protectSecret("") == "" and unprotectSecret("") == ""
    check unprotectSecret("plain-old-key") == "plain-old-key"
    check unprotectSecret("dpapi:not base64 !!") == ""
    check unprotectSecret("dpapi:AAAA") == ""   # valid base64, not a DPAPI blob

suite "winsys autostart":
  const TestValue = "winsys_test_autostart"
  test "on, off and off again":
    setAutostart(TestValue, true)
    check isAutostart(TestValue)
    var command: array[1024, WCHAR]
    var size = DWORD(sizeof(command))
    check RegGetValueW(HKEY_CURRENT_USER, r"Software\Microsoft\Windows\CurrentVersion\Run", TestValue, RRF_RT_REG_SZ, nil, addr command[0], addr size) == 0
    check $(addr command[0]) == "\"" & getAppFilename() & "\""
    check int(size) == (getAppFilename().len + 3) * 2   # ends at the closing quote, no stray NULs
    setAutostart(TestValue, false)
    check not isAutostart(TestValue)
    setAutostart(TestValue, false)   # removing a missing entry is harmless
    check not isAutostart(TestValue)
