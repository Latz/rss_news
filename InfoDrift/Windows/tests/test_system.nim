## Win32 helpers shared by the dialogs (wincontrols) and the autostart registry
## entry, tested on hidden windows and in-memory bitmaps.

import std/[unittest, strutils]
import winim/lean
import winim/inc/commctrl
import infodrift/autostart
import infodrift/dialogs/wincontrols

proc parent(): HWND =
  CreateWindowExW(DWORD(0), "STATIC", "test", DWORD(WS_POPUP), -32000, -32000, 300, 200,
                  0, 0, GetModuleHandleW(nil), nil)

const TestValue = "InfoDriftTestEntry"

suite "autostart":
  teardown:
    setAutostart(false, TestValue)

  test "the Run-key entry can be set, read and removed":
    setAutostart(false, TestValue)
    check not isAutostart(TestValue)
    setAutostart(true, TestValue)
    check isAutostart(TestValue)
    setAutostart(false, TestValue)
    check not isAutostart(TestValue)

  test "removing an entry that is not there is harmless":
    setAutostart(false, TestValue)
    setAutostart(false, TestValue)
    check not isAutostart(TestValue)

  test "the stored command is the quoted path of this executable":
    setAutostart(true, TestValue)
    var buf: array[600, WCHAR]
    var size = DWORD(sizeof(buf))
    check RegGetValueW(HKEY_CURRENT_USER, r"Software\\Microsoft\\Windows\\CurrentVersion\\Run", TestValue,
                       RRF_RT_REG_SZ, nil, addr buf[0], addr size) == 0
    let cmd = $cast[WideCString](addr buf[0])
    check cmd.len > 2 and cmd[0] == '"' and cmd[^1] == '"'
    check cmd.toLowerAscii().contains("test_system")

suite "wincontrols: controls and helpers":
  test "edit text round-trips including non-ASCII characters":
    let parentWindow = parent()
    discard makeEdit(parentWindow, "Grüße – 日本", 0, 0, 100, 20, 7001)
    check getEditTextW(parentWindow, 7001) == "Grüße – 日本"
    discard SetWindowTextW(GetDlgItem(parentWindow, 7001), "plain")
    check getEditTextW(parentWindow, 7001) == "plain"

  test "getSpinInt parses numbers and falls back to 0":
    let parentWindow = parent()
    discard makeEdit(parentWindow, "42", 0, 0, 50, 20, 7002)
    check getSpinInt(parentWindow, 7002) == 42
    discard SetWindowTextW(GetDlgItem(parentWindow, 7002), "-7")
    check getSpinInt(parentWindow, 7002) == -7
    discard SetWindowTextW(GetDlgItem(parentWindow, 7002), "abc")
    check getSpinInt(parentWindow, 7002) == 0
    discard SetWindowTextW(GetDlgItem(parentWindow, 7002), "")
    check getSpinInt(parentWindow, 7002) == 0

  test "getEditText (ASCII fields) reads plain text":
    let parentWindow = parent()
    discard makeEdit(parentWindow, "ascii", 0, 0, 50, 20, 7003)
    check getEditText(parentWindow, 7003) == "ascii"

  test "a switch keeps its state; a click flips it; a real checkbox is read the same way":
    let parentWindow = parent()
    discard makeSwitch(parentWindow, "Label", 0, 100, 0, 7004, true)
    check getCheckBox(parentWindow, 7004)
    setCheckBox(parentWindow, 7004, false)
    check not getCheckBox(parentWindow, 7004)
    var res: LRESULT
    let switchControl = GetDlgItem(parentWindow, 7004)
    check handleThemeMsg(parentWindow, WM_COMMAND, MAKEWPARAM(7004, BN_CLICKED), cast[LPARAM](switchControl), res) == false
    check getCheckBox(parentWindow, 7004)                      # flipped (the parent's own handler still runs afterwards)
    let checkbox = CreateWindowExW(DWORD(0), "BUTTON", "box", DWORD(WS_CHILD or BS_AUTOCHECKBOX),
                             0, 30, 80, 20, parentWindow, HMENU(7005), GetModuleHandleW(nil), nil)
    check checkbox != 0
    setCheckBox(parentWindow, 7005, true)
    check getCheckBox(parentWindow, 7005)

  test "registerDialogClass registers a class once":
    registerDialogClass("InfoDriftTestClass", DefWindowProcW)
    registerDialogClass("InfoDriftTestClass", DefWindowProcW)
    var windowClass: WNDCLASSEXW
    windowClass.cbSize = UINT(sizeof(WNDCLASSEXW))
    check GetClassInfoExW(GetModuleHandleW(nil), "InfoDriftTestClass", addr windowClass) != 0

  test "applyModernStyle gives every control the UI font":
    let parentWindow = parent()
    discard makeEdit(parentWindow, "x", 0, 0, 50, 20, 7006)
    makeButton(parentWindow, "Btn", 0, 30, 60, 24, 7007)
    applyModernStyle(parentWindow)
    check SendMessageW(GetDlgItem(parentWindow, 7006), WM_GETFONT, 0, 0) != 0
    check SendMessageW(GetDlgItem(parentWindow, 7007), WM_GETFONT, 0, 0) != 0

  test "addTabStops makes edits and buttons tab stops but not group boxes":
    let parentWindow = parent()
    discard makeEdit(parentWindow, "x", 0, 0, 50, 20, 7008)
    makeButton(parentWindow, "Btn", 0, 30, 60, 24, 7009)
    let groupBox = CreateWindowExW(DWORD(0), "BUTTON", "Group", DWORD(WS_CHILD or BS_GROUPBOX),
                             0, 60, 100, 40, parentWindow, HMENU(7010), GetModuleHandleW(nil), nil)
    discard EnumChildWindows(parentWindow, addTabStops, 0)
    check (GetWindowLongW(GetDlgItem(parentWindow, 7008), GWL_STYLE) and WS_TABSTOP) != 0
    check (GetWindowLongW(GetDlgItem(parentWindow, 7009), GWL_STYLE) and WS_TABSTOP) != 0
    check (GetWindowLongW(groupBox, GWL_STYLE) and WS_TABSTOP) == 0

proc renderSwitch(parentWindow: HWND, id: int): HDC =
  ## Paints the switch `id` into a memory bitmap through WM_DRAWITEM.
  let screen = GetDC(0)
  result = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, 44, 22)
  discard SelectObject(result, cast[HGDIOBJ](bmp))
  discard ReleaseDC(0, screen)
  var drawItem: DRAWITEMSTRUCT
  drawItem.CtlType = ODT_BUTTON
  drawItem.CtlID = UINT(id)
  drawItem.hwndItem = GetDlgItem(parentWindow, int32(id))
  drawItem.hDC = result
  drawItem.rcItem = RECT(left: 0, top: 0, right: 44, bottom: 22)
  var res: LRESULT
  check handleThemeMsg(parentWindow, WM_DRAWITEM, WPARAM(id), cast[LPARAM](addr drawItem), res)
  check res == 1

suite "wincontrols: switch painting and themes":
  teardown:
    setDialogTheme(-1)

  test "light theme: red track when off, green when on, white knob":
    setDialogTheme(0)
    let parentWindow = parent()
    applyModernStyle(parentWindow)
    discard makeSwitch(parentWindow, "x", 0, 0, 0, 7101, false)
    var deviceContext = renderSwitch(parentWindow, 7101)
    check GetPixel(deviceContext, 38, 11) == 0x002828C6            # track (knob is on the left)
    check GetPixel(deviceContext, 6, 11) == 0x00FFFFFF             # knob
    setCheckBox(parentWindow, 7101, true)
    deviceContext = renderSwitch(parentWindow, 7101)
    check GetPixel(deviceContext, 6, 11) == 0x0043A02E             # track (knob is on the right)
    check GetPixel(deviceContext, 38, 11) == 0x00FFFFFF

  test "dark theme: dimmed track colours and a black knob":
    setDialogTheme(1)
    let parentWindow = parent()
    applyModernStyle(parentWindow)
    check darkThemeActive()
    discard makeSwitch(parentWindow, "x", 0, 0, 0, 7102, false)
    var deviceContext = renderSwitch(parentWindow, 7102)
    check GetPixel(deviceContext, 38, 11) == 0x001A1A80
    check GetPixel(deviceContext, 6, 11) == 0x00000000
    setCheckBox(parentWindow, 7102, true)
    deviceContext = renderSwitch(parentWindow, 7102)
    check GetPixel(deviceContext, 6, 11) == 0x002C681E

  test "setDialogTheme forces the mode; -1 follows Windows":
    setDialogTheme(1)
    check dialogThemeForce() == 1
    let parentWindow = parent()
    retheme(parentWindow)
    check darkThemeActive()
    setDialogTheme(0)
    retheme(parentWindow)
    check not darkThemeActive()
    setDialogTheme(-1)
    check dialogThemeForce() == -1

  test "dark mode paints the window background and colours the edit fields":
    setDialogTheme(1)
    let parentWindow = parent()
    applyModernStyle(parentWindow)
    let screen = GetDC(0)
    let deviceContext = CreateCompatibleDC(screen)
    discard SelectObject(deviceContext, cast[HGDIOBJ](CreateCompatibleBitmap(screen, 50, 50)))
    var res: LRESULT
    check handleThemeMsg(parentWindow, WM_ERASEBKGND, WPARAM(deviceContext), 0, res)
    check GetPixel(deviceContext, 5, 5) == 0x00202020
    let edit = makeEdit(parentWindow, "x", 0, 0, 50, 20, 7103)
    check handleThemeMsg(parentWindow, WM_CTLCOLOREDIT, WPARAM(deviceContext), cast[LPARAM](edit), res)
    check GetTextColor(deviceContext) == 0x00F0F0F0
    check res != 0                                       # a brush for the field background
    discard ReleaseDC(0, screen)

  test "in light mode the colour messages are left to Windows":
    setDialogTheme(0)
    let parentWindow = parent()
    applyModernStyle(parentWindow)
    var res: LRESULT
    check not handleThemeMsg(parentWindow, WM_ERASEBKGND, 0, 0, res)
    check not handleThemeMsg(parentWindow, WM_CTLCOLOREDIT, 0, 0, res)

  test "list views get the dark colours only in dark mode":
    let parentWindow = parent()
    let listView = CreateWindowExW(DWORD(0), "SysListView32", "", DWORD(WS_CHILD or LVS_REPORT),
                             0, 0, 100, 100, parentWindow, HMENU(7104), GetModuleHandleW(nil), nil)
    setDialogTheme(0); applyModernStyle(parentWindow)
    let light = SendMessageW(listView, 0x1000, 0, 0)          # LVM_GETBKCOLOR
    darkListColors(listView)
    check SendMessageW(listView, 0x1000, 0, 0) == light       # unchanged in light mode
    setDialogTheme(1); applyModernStyle(parentWindow)
    darkListColors(listView)
    check SendMessageW(listView, 0x1000, 0, 0) == 0x002B2B2B
    check SendMessageW(listView, 0x1023, 0, 0) == 0x00F0F0F0  # LVM_GETTEXTCOLOR

  test "runModal returns once the dialog is destroyed and re-enables the owner":
    let owner = parent()
    let dlg = parent()
    # a timer callback destroys the dialog from inside the modal loop
    discard SetTimer(dlg, 2, 100, cast[TIMERPROC](proc(h: HWND, message: UINT, id: UINT_PTR, tickTime: DWORD) {.stdcall.} =
      discard DestroyWindow(h)))
    runModal(owner, dlg)
    check IsWindow(dlg) == 0
    check IsWindowEnabled(owner) != 0
