## Small Win32 dialog-control helpers shared by settingsdialog.nim and
## debugdialog.nim: reading control values back and creating simple
## label/edit/checkbox/button children in a WM_CREATE handler.

import std/strutils
import winim/lean

proc getEditText*(hwnd: HWND, id: int): string =
  let h = GetDlgItem(hwnd, id.int32)
  let len = GetWindowTextLengthW(h) + 1
  var buf = newSeq[WCHAR](len)
  discard GetWindowTextW(h, cast[LPWSTR](addr buf[0]), len.int32)
  result = ""
  for w in buf:
    if w == 0: break
    result.add(char(w.int and 0xFF))  # ASCII range only for these fields

proc getEditTextW*(hwnd: HWND, id: int): string =
  let h = GetDlgItem(hwnd, id.int32)
  let len = GetWindowTextLengthW(h) + 1
  var buf = newSeq[WCHAR](len + 1)
  discard GetWindowTextW(h, cast[LPWSTR](addr buf[0]), (len + 1).int32)
  # Convert WCHAR array to UTF-8 Nim string
  var utf8: string = ""
  var i = 0
  while i < buf.len and buf[i] != 0:
    let c = buf[i].int
    if c < 0x80:
      utf8.add(char(c))
    elif c < 0x800:
      utf8.add(char(0xC0 or (c shr 6)))
      utf8.add(char(0x80 or (c and 0x3F)))
    else:
      utf8.add(char(0xE0 or (c shr 12)))
      utf8.add(char(0x80 or ((c shr 6) and 0x3F)))
      utf8.add(char(0x80 or (c and 0x3F)))
    inc i
  result = utf8

proc getCheckBox*(hwnd: HWND, id: int): bool =
  SendDlgItemMessageW(hwnd, id.int32, BM_GETCHECK, 0, 0) == BST_CHECKED

proc getSpinInt*(hwnd: HWND, id: int): int =
  try: parseInt(getEditText(hwnd, id))
  except: 0

proc makeLabel*(parent: HWND, text: string, x, y, w, h: int32) =
  discard CreateWindowExW(DWORD(0), "STATIC", text,
    DWORD(WS_CHILD or WS_VISIBLE or SS_LEFT),
    x, y, w, h, parent, 0, GetModuleHandleW(nil), nil)

proc makeEdit*(parent: HWND, text: string, x, y, w, h, id: int32,
              multiline = false): HWND =
  let multiStyle = if multiline: ES_MULTILINE or ES_WANTRETURN or WS_VSCROLL or ES_AUTOVSCROLL else: 0
  let style = DWORD(WS_CHILD or WS_VISIBLE or WS_BORDER or ES_AUTOHSCROLL or multiStyle)
  result = CreateWindowExW(DWORD(WS_EX_CLIENTEDGE), "EDIT", text,
    style, x, y, w, h, parent, HMENU(id),
    GetModuleHandleW(nil), nil)

proc makeCheck*(parent: HWND, text: string, x, y, w, h, id: int32,
               checked: bool): HWND =
  let hw = CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_AUTOCHECKBOX),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)
  discard SendMessageW(hw, BM_SETCHECK, if checked: BST_CHECKED else: BST_UNCHECKED, 0)
  hw

proc makeButton*(parent: HWND, text: string, x, y, w, h, id: int32) =
  discard CreateWindowExW(DWORD(0), "BUTTON", text,
    DWORD(WS_CHILD or WS_VISIBLE or BS_PUSHBUTTON),
    x, y, w, h, parent, HMENU(id), GetModuleHandleW(nil), nil)
