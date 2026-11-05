## The fetch log window: the daemon's log lines (feeds checked, new articles, errors), polled every 2 s while it is open.
## The request goes through the feedlink thread (linkRequestLog); the answer arrives in fetching.collectLink -> logAdd.
import winim/lean
import feedlink, feedbackend

const
  ClassName = "ReaderFetchLog"
  PollTimer = 1
  PollMs = 2000
  MaxChars = 300_000   # the edit control holds ~30k lines; past this the oldest half goes

var
  logWnd, logEdit: HWND
  logFont: HFONT
  lastLine: int64   # number of the newest log line shown (the next request asks for the ones after it)

proc logAdd*(reply: LogReply, wanted: proc (line: string): bool) =
  ## New lines from the daemon that `wanted` accepts (an error replaces the title, the text stays).
  if logWnd == 0: return
  discard SetWindowTextW(logWnd, newWideCString(if reply.error.len > 0: "Fetch log - " & reply.error else: "Fetch log"))
  if reply.error.len > 0 or reply.lines.len == 0:
    if reply.error.len == 0: lastLine = reply.last
    return
  lastLine = reply.last
  var chunk = ""
  for line in reply.lines: chunk.add line & "\r\n"
  let length = int(GetWindowTextLengthW(logEdit))
  if length + chunk.len > MaxChars:   # shortcut: cuts at a character offset, the first remaining line may be partial
    discard SendMessageW(logEdit, EM_SETSEL, WPARAM(0), LPARAM(length div 2))
    discard SendMessageW(logEdit, EM_REPLACESEL, WPARAM(0), cast[LPARAM](newWideCString("")))
  let end2 = int(GetWindowTextLengthW(logEdit))
  discard SendMessageW(logEdit, EM_SETSEL, WPARAM(end2), LPARAM(end2))
  discard SendMessageW(logEdit, EM_REPLACESEL, WPARAM(0), cast[LPARAM](newWideCString(chunk)))
  discard SendMessageW(logEdit, EM_SCROLLCARET, 0, 0)

proc logProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_SIZE:
    discard MoveWindow(logEdit, 0, 0, int32(LOWORD(lp)), int32(HIWORD(lp)), TRUE)
    return 0
  of WM_TIMER:
    linkRequestLog(lastLine)
    return 0
  of WM_DESTROY:
    discard KillTimer(h, PollTimer)
    logWnd = 0
    logEdit = 0
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc openLogWindow*() =
  if logWnd != 0:
    discard SetForegroundWindow(logWnd)
    return
  let instance = GetModuleHandleW(nil)
  var wc: WNDCLASSW
  wc.lpfnWndProc = logProc
  wc.hInstance = instance
  wc.lpszClassName = newWideCString(ClassName)
  wc.hCursor = LoadCursor(0, IDC_ARROW)
  wc.hbrBackground = HBRUSH(COLOR_WINDOW + 1)
  discard RegisterClassW(addr wc)   # fails harmlessly the second time
  logWnd = CreateWindowExW(0, newWideCString(ClassName), newWideCString("Fetch log"), WS_OVERLAPPEDWINDOW or WS_VISIBLE,
                           CW_USEDEFAULT, CW_USEDEFAULT, 1000, 600, 0, 0, instance, nil)
  logEdit = CreateWindowExW(0, newWideCString("EDIT"), nil,
                            WS_CHILD or WS_VISIBLE or WS_VSCROLL or WS_HSCROLL or ES_MULTILINE or ES_READONLY or ES_AUTOVSCROLL or ES_AUTOHSCROLL,
                            0, 0, 0, 0, logWnd, 0, instance, nil)
  if logFont == 0:
    logFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, 0, FIXED_PITCH, newWideCString("Consolas"))
  discard SendMessageW(logEdit, WM_SETFONT, WPARAM(logFont), LPARAM(TRUE))
  discard SendMessageW(logEdit, EM_SETLIMITTEXT, WPARAM(MaxChars + 100_000), 0)
  var rect: RECT
  discard GetClientRect(logWnd, addr rect)
  discard MoveWindow(logEdit, 0, 0, rect.right, rect.bottom, TRUE)
  lastLine = 0
  discard SetTimer(logWnd, PollTimer, PollMs, nil)
  linkRequestLog(0)
