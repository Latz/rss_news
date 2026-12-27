## The fetch log window: the daemon's log lines (feeds checked, new articles, errors), polled every 2 s while it is open.
## The request goes through the feedlink thread (linkRequestLog); the answer arrives in fetching.collectLink -> logAdd.
## The box at the top shows only the lines that contain its text (ignoring case).
##
## Input:  the daemon's log lines with a filter for those that matter (logAdd), window messages (logDialogMessage).
## Output: the window with the lines; logDialogMessage: whether the message was its own.
import std/strutils
import winim/lean
import feedlink, feedbackend
import gettext_i18n

useDomain "feedmatrix"

const
  ClassName = "FeedMatrixFetchLog"
  PollTimer = 1
  PollMs = 2000
  MaxLines = 5000   # kept lines; past this the oldest go
  BoxHeight = 26

var
  logWnd, logEdit, boxEdit: HWND
  logFont: HFONT
  kept: seq[string]   # the lines the user wants, before the box filters them
  lastLine: int64     # number of the newest log line received (the next request asks for the ones after it)

proc boxText(): string =
  ## The text of the filter box.
  ## Input:  none (boxEdit)
  ## Output: the text, at most 255 characters
  var buffer: array[256, WCHAR]
  discard GetWindowTextW(boxEdit, addr buffer[0], 256)
  $(addr buffer[0])

proc show() =
  ## Shows the kept lines that hold the text of the filter box, scrolled to the end.
  ## Input:  none (kept)
  ## Output: the window's text
  let needle = boxText().toLowerAscii()
  var text = ""
  for line in kept:
    if needle.len == 0 or needle in line.toLowerAscii(): text.add line & "\r\n"
  discard SetWindowTextW(logEdit, newWideCString(text))
  discard SendMessageW(logEdit, WM_VSCROLL, WPARAM(SB_BOTTOM), 0)

proc logAdd*(reply: LogReply, wanted: proc (line: string): bool) =
  ## New lines from the daemon that `wanted` accepts (an error replaces the title, the text stays).
  ## Input:  reply: the daemon's answer; wanted: says whether a line is kept
  ## Output: kept, lastLine, the window's text and title; nothing while it is closed
  if logWnd == 0: return
  discard SetWindowTextW(logWnd, newWideCString(if reply.error.len > 0: tr("Fetch log - $1", [reply.error]) else: tr("Fetch log")))
  if reply.error.len > 0: return
  lastLine = reply.last
  var added = false
  for line in reply.lines:
    if wanted(line):
      kept.add line
      added = true
  if not added: return
  if kept.len > MaxLines: kept = kept[kept.len - MaxLines .. ^1]
  show()

proc logProc(windowHandle: HWND, message: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  ## The window procedure of the log window.
  ## Input:  windowHandle, message, wParam, lParam: as Windows sent them
  ## Output: the message's result
  case message
  of WM_SIZE:
    discard MoveWindow(boxEdit, 0, 0, int32(LOWORD(lParam)), BoxHeight, TRUE)
    discard MoveWindow(logEdit, 0, BoxHeight, int32(LOWORD(lParam)), int32(HIWORD(lParam)) - BoxHeight, TRUE)
    return 0
  of WM_COMMAND:
    if HIWORD(wParam) == EN_CHANGE and lParam == boxEdit: show()
    return 0
  of WM_SETFOCUS:
    discard SetFocus(boxEdit)
    return 0
  of WM_TIMER:
    linkRequestLog(lastLine)
    return 0
  of WM_DESTROY:
    discard KillTimer(windowHandle, PollTimer)
    logWnd = 0
    logEdit = 0
    boxEdit = 0
    return 0
  else: discard
  DefWindowProcW(windowHandle, message, wParam, lParam)

proc logDialogMessage*(msg: var MSG): bool =
  ## Keys of the open log window: Tab / Shift-Tab switch between the filter box and the log (the multi-line edit
  ## would keep Tab, IsDialogMessage does not help there), Esc closes the window.
  ## Input:  msg: the message from the message loop
  ## Output: true: it is done and must not be dispatched
  if logWnd == 0 or msg.message != WM_KEYDOWN or (msg.hwnd != boxEdit and msg.hwnd != logEdit): return false
  case msg.wParam.int
  of VK_TAB.int: discard SetFocus(if msg.hwnd == boxEdit: logEdit else: boxEdit)
  of VK_ESCAPE.int: discard DestroyWindow(logWnd)
  else: return false
  true

proc openLogWindow*() =
  ## Opens the log window, or brings the open one to the front.
  ## Input:  none
  ## Output: the window, its poll timer started, the first lines asked from the daemon
  if logWnd != 0:
    discard SetForegroundWindow(logWnd)
    return
  let instance = GetModuleHandleW(nil)
  var windowClass: WNDCLASSW
  windowClass.lpfnWndProc = logProc
  windowClass.hInstance = instance
  windowClass.lpszClassName = newWideCString(ClassName)
  windowClass.hCursor = LoadCursor(0, IDC_ARROW)
  windowClass.hbrBackground = HBRUSH(COLOR_WINDOW + 1)
  discard RegisterClassW(addr windowClass)   # fails harmlessly the second time
  logWnd = CreateWindowExW(0, newWideCString(ClassName), newWideCString(tr("Fetch log")), WS_OVERLAPPEDWINDOW or WS_VISIBLE,
                           CW_USEDEFAULT, CW_USEDEFAULT, 1000, 600, 0, 0, instance, nil)
  boxEdit = CreateWindowExW(WS_EX_CLIENTEDGE, newWideCString("EDIT"), nil, WS_CHILD or WS_VISIBLE or ES_AUTOHSCROLL,
                            0, 0, 0, 0, logWnd, 0, instance, nil)
  logEdit = CreateWindowExW(0, newWideCString("EDIT"), nil,
                            WS_CHILD or WS_VISIBLE or WS_VSCROLL or WS_HSCROLL or ES_MULTILINE or ES_READONLY or ES_AUTOVSCROLL or ES_AUTOHSCROLL,
                            0, 0, 0, 0, logWnd, 0, instance, nil)
  if logFont == 0:
    logFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, 0, FIXED_PITCH, newWideCString("Consolas"))
  for edit in [boxEdit, logEdit]: discard SendMessageW(edit, WM_SETFONT, WPARAM(logFont), LPARAM(TRUE))
  discard SendMessageW(logEdit, EM_SETLIMITTEXT, WPARAM(0x7FFFFFFE), 0)
  var rect: RECT
  discard GetClientRect(logWnd, addr rect)
  discard SendMessageW(logWnd, WM_SIZE, 0, MAKELPARAM(rect.right, rect.bottom))
  lastLine = 0
  kept.setLen(0)
  discard SetFocus(boxEdit)
  discard SetTimer(logWnd, PollTimer, PollMs, nil)
  linkRequestLog(0)
