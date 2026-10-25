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
    let p = parent()
    discard makeEdit(p, "Grüße – 日本", 0, 0, 100, 20, 7001)
    check getEditTextW(p, 7001) == "Grüße – 日本"
    discard SetWindowTextW(GetDlgItem(p, 7001), "plain")
    check getEditTextW(p, 7001) == "plain"

  test "getSpinInt parses numbers and falls back to 0":
    let p = parent()
    discard makeEdit(p, "42", 0, 0, 50, 20, 7002)
    check getSpinInt(p, 7002) == 42
    discard SetWindowTextW(GetDlgItem(p, 7002), "-7")
    check getSpinInt(p, 7002) == -7
    discard SetWindowTextW(GetDlgItem(p, 7002), "abc")
    check getSpinInt(p, 7002) == 0
    discard SetWindowTextW(GetDlgItem(p, 7002), "")
    check getSpinInt(p, 7002) == 0

  test "getEditText (ASCII fields) reads plain text":
    let p = parent()
    discard makeEdit(p, "ascii", 0, 0, 50, 20, 7003)
    check getEditText(p, 7003) == "ascii"

  test "a switch keeps its state; a click flips it; a real checkbox is read the same way":
    let p = parent()
    discard makeSwitch(p, "Label", 0, 100, 0, 7004, true)
    check getCheckBox(p, 7004)
    setCheckBox(p, 7004, false)
    check not getCheckBox(p, 7004)
    var res: LRESULT
    let sw = GetDlgItem(p, 7004)
    check handleThemeMsg(p, WM_COMMAND, MAKEWPARAM(7004, BN_CLICKED), cast[LPARAM](sw), res) == false
    check getCheckBox(p, 7004)                      # flipped (the parent's own handler still runs afterwards)
    let cb = CreateWindowExW(DWORD(0), "BUTTON", "box", DWORD(WS_CHILD or BS_AUTOCHECKBOX),
                             0, 30, 80, 20, p, HMENU(7005), GetModuleHandleW(nil), nil)
    check cb != 0
    setCheckBox(p, 7005, true)
    check getCheckBox(p, 7005)

  test "registerDialogClass registers a class once":
    registerDialogClass("InfoDriftTestClass", DefWindowProcW)
    registerDialogClass("InfoDriftTestClass", DefWindowProcW)
    var wc: WNDCLASSEXW
    wc.cbSize = UINT(sizeof(WNDCLASSEXW))
    check GetClassInfoExW(GetModuleHandleW(nil), "InfoDriftTestClass", addr wc) != 0

  test "applyModernStyle gives every control the UI font":
    let p = parent()
    discard makeEdit(p, "x", 0, 0, 50, 20, 7006)
    makeButton(p, "Btn", 0, 30, 60, 24, 7007)
    applyModernStyle(p)
    check SendMessageW(GetDlgItem(p, 7006), WM_GETFONT, 0, 0) != 0
    check SendMessageW(GetDlgItem(p, 7007), WM_GETFONT, 0, 0) != 0

  test "addTabStops makes edits and buttons tab stops but not group boxes":
    let p = parent()
    discard makeEdit(p, "x", 0, 0, 50, 20, 7008)
    makeButton(p, "Btn", 0, 30, 60, 24, 7009)
    let gb = CreateWindowExW(DWORD(0), "BUTTON", "Group", DWORD(WS_CHILD or BS_GROUPBOX),
                             0, 60, 100, 40, p, HMENU(7010), GetModuleHandleW(nil), nil)
    discard EnumChildWindows(p, addTabStops, 0)
    check (GetWindowLongW(GetDlgItem(p, 7008), GWL_STYLE) and WS_TABSTOP) != 0
    check (GetWindowLongW(GetDlgItem(p, 7009), GWL_STYLE) and WS_TABSTOP) != 0
    check (GetWindowLongW(gb, GWL_STYLE) and WS_TABSTOP) == 0

proc renderSwitch(p: HWND, id: int): HDC =
  ## Paints the switch `id` into a memory bitmap through WM_DRAWITEM.
  let screen = GetDC(0)
  result = CreateCompatibleDC(screen)
  let bmp = CreateCompatibleBitmap(screen, 44, 22)
  discard SelectObject(result, cast[HGDIOBJ](bmp))
  discard ReleaseDC(0, screen)
  var di: DRAWITEMSTRUCT
  di.CtlType = ODT_BUTTON
  di.CtlID = UINT(id)
  di.hwndItem = GetDlgItem(p, int32(id))
  di.hDC = result
  di.rcItem = RECT(left: 0, top: 0, right: 44, bottom: 22)
  var res: LRESULT
  check handleThemeMsg(p, WM_DRAWITEM, WPARAM(id), cast[LPARAM](addr di), res)
  check res == 1

suite "wincontrols: switch painting and themes":
  teardown:
    setDialogTheme(-1)

  test "light theme: red track when off, green when on, white knob":
    setDialogTheme(0)
    let p = parent()
    applyModernStyle(p)
    discard makeSwitch(p, "x", 0, 0, 0, 7101, false)
    var dc = renderSwitch(p, 7101)
    check GetPixel(dc, 38, 11) == 0x002828C6            # track (knob is on the left)
    check GetPixel(dc, 6, 11) == 0x00FFFFFF             # knob
    setCheckBox(p, 7101, true)
    dc = renderSwitch(p, 7101)
    check GetPixel(dc, 6, 11) == 0x0043A02E             # track (knob is on the right)
    check GetPixel(dc, 38, 11) == 0x00FFFFFF

  test "dark theme: dimmed track colours and a black knob":
    setDialogTheme(1)
    let p = parent()
    applyModernStyle(p)
    check darkThemeActive()
    discard makeSwitch(p, "x", 0, 0, 0, 7102, false)
    var dc = renderSwitch(p, 7102)
    check GetPixel(dc, 38, 11) == 0x001A1A80
    check GetPixel(dc, 6, 11) == 0x00000000
    setCheckBox(p, 7102, true)
    dc = renderSwitch(p, 7102)
    check GetPixel(dc, 6, 11) == 0x002C681E

  test "setDialogTheme forces the mode; -1 follows Windows":
    setDialogTheme(1)
    check dialogThemeForce() == 1
    let p = parent()
    retheme(p)
    check darkThemeActive()
    setDialogTheme(0)
    retheme(p)
    check not darkThemeActive()
    setDialogTheme(-1)
    check dialogThemeForce() == -1

  test "dark mode paints the window background and colours the edit fields":
    setDialogTheme(1)
    let p = parent()
    applyModernStyle(p)
    let screen = GetDC(0)
    let dc = CreateCompatibleDC(screen)
    discard SelectObject(dc, cast[HGDIOBJ](CreateCompatibleBitmap(screen, 50, 50)))
    var res: LRESULT
    check handleThemeMsg(p, WM_ERASEBKGND, WPARAM(dc), 0, res)
    check GetPixel(dc, 5, 5) == 0x00202020
    let e = makeEdit(p, "x", 0, 0, 50, 20, 7103)
    check handleThemeMsg(p, WM_CTLCOLOREDIT, WPARAM(dc), cast[LPARAM](e), res)
    check GetTextColor(dc) == 0x00F0F0F0
    check res != 0                                       # a brush for the field background
    discard ReleaseDC(0, screen)

  test "in light mode the colour messages are left to Windows":
    setDialogTheme(0)
    let p = parent()
    applyModernStyle(p)
    var res: LRESULT
    check not handleThemeMsg(p, WM_ERASEBKGND, 0, 0, res)
    check not handleThemeMsg(p, WM_CTLCOLOREDIT, 0, 0, res)

  test "list views get the dark colours only in dark mode":
    let p = parent()
    let lv = CreateWindowExW(DWORD(0), "SysListView32", "", DWORD(WS_CHILD or LVS_REPORT),
                             0, 0, 100, 100, p, HMENU(7104), GetModuleHandleW(nil), nil)
    setDialogTheme(0); applyModernStyle(p)
    let light = SendMessageW(lv, 0x1000, 0, 0)          # LVM_GETBKCOLOR
    darkListColors(lv)
    check SendMessageW(lv, 0x1000, 0, 0) == light       # unchanged in light mode
    setDialogTheme(1); applyModernStyle(p)
    darkListColors(lv)
    check SendMessageW(lv, 0x1000, 0, 0) == 0x002B2B2B
    check SendMessageW(lv, 0x1023, 0, 0) == 0x00F0F0F0  # LVM_GETTEXTCOLOR

  test "runModal returns once the dialog is destroyed and re-enables the owner":
    let owner = parent()
    let dlg = parent()
    # a timer callback destroys the dialog from inside the modal loop
    discard SetTimer(dlg, 2, 100, cast[TIMERPROC](proc(h: HWND, m: UINT, id: UINT_PTR, tm: DWORD) {.stdcall.} =
      discard DestroyWindow(h)))
    runModal(owner, dlg)
    check IsWindow(dlg) == 0
    check IsWindowEnabled(owner) != 0
