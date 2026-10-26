## The settings window: intervals, feeddaemon, theme and the feed list (one "Name | URL" per line, as in feeds.txt).
## Same fields as the Linux version; a plain Win32 window with standard controls, created in code.
import std/strutils
import winim/lean
import settings, wstr

type SaveHandler* = proc (s: Settings, feedsText: string, daemonNever: bool) {.nimcall.}

const
  IDC_ROTATE = 201
  IDC_REFRESH = 202
  IDC_THEME = 203
  IDC_DAEMON = 204
  IDC_FEEDS = 205
  W = 520                    ## client size in DIPs
  H = 470

var
  dlg: HWND
  handler: SaveHandler
  font: HFONT
  actCtx: HANDLE = INVALID_HANDLE_VALUE
  dpi = 1'f32
  init: tuple[s: Settings, feeds: string, never: bool]

proc windowText(h: HWND): string =
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 1)
  let got = GetWindowTextW(h, cast[LPWSTR](addr buf[0]), n + 1)
  let bytes = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](addr buf[0]), got, nil, 0, nil, nil)
  result = newString(bytes)
  if bytes > 0:
    discard WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](addr buf[0]), got, cast[LPSTR](addr result[0]), bytes, nil, nil)

proc ensureVisualStyles() =
  ## Common controls 6 (themed buttons, edits, combo) without a manifest in the exe: activate shell32's own
  ## manifest (resource 124) while the controls are created.
  if actCtx != INVALID_HANDLE_VALUE: return
  var path = newSeq[uint16](MAX_PATH)
  let n = GetSystemDirectoryW(cast[LPWSTR](addr path[0]), MAX_PATH)
  var src = path[0 ..< n] & toWz("\\shell32.dll")
  var ctx = ACTCTXW(cbSize: sizeof(ACTCTXW).ULONG, lpSource: wp(src),
                    dwFlags: ACTCTX_FLAG_RESOURCE_NAME_VALID, lpResourceName: MAKEINTRESOURCEW(124))
  actCtx = CreateActCtxW(addr ctx)

proc px(value: int): int32 = int32(float32(value) * dpi + 0.5)

proc child(parent: HWND, cls, text: string, style: DWORD, x, y, w, h: int, id = 0, exStyle: DWORD = 0): HWND =
  var className = toWz(cls)
  var wideText = toWz(text)
  result = CreateWindowExW(exStyle, wp(className), wp(wideText), WS_CHILD or WS_VISIBLE or style, px(x), px(y), px(w), px(h),
                           parent, HMENU(id), GetModuleHandleW(nil), nil)
  SendMessageW(result, WM_SETFONT, WPARAM(font), TRUE)

proc label(parent: HWND, text: string, x, y, w: int) =
  discard child(parent, "STATIC", text, 0, x, y + 3, w, 20)

proc closeDialog() =
  if dlg != 0:
    let dialog = dlg
    dlg = 0
    DestroyWindow(dialog)

proc save() =
  var settings = DefaultSettings
  try: settings.rotateSec = parseInt(windowText(GetDlgItem(dlg, IDC_ROTATE)).strip)
  except ValueError: settings.rotateSec = init.s.rotateSec
  try: settings.refreshMin = parseInt(windowText(GetDlgItem(dlg, IDC_REFRESH)).strip)
  except ValueError: settings.refreshMin = init.s.refreshMin
  settings.theme = ThemeMode(clamp(SendMessageW(GetDlgItem(dlg, IDC_THEME), CB_GETCURSEL, 0, 0).int, 0, ord(high(ThemeMode))))
  let never = SendMessageW(GetDlgItem(dlg, IDC_DAEMON), BM_GETCHECK, 0, 0) != BST_CHECKED
  let feedsText = windowText(GetDlgItem(dlg, IDC_FEEDS)).replace("\r\n", "\n")
  closeDialog()
  if handler != nil: handler(settings.clamped, feedsText, never)

proc build(h: HWND) =
  var cookie: ULONG_PTR
  let activated = actCtx != INVALID_HANDLE_VALUE and ActivateActCtx(actCtx, addr cookie) != 0
  const L = 16
  const C = 300
  label(h, "Headline changes every (seconds)", L, 16, 270)
  discard child(h, "EDIT", $init.s.rotateSec, WS_TABSTOP or ES_NUMBER or ES_AUTOHSCROLL, C, 16, 80, 24,
                IDC_ROTATE, WS_EX_CLIENTEDGE)
  label(h, "Fetch feeds every (minutes)", L, 50, 270)
  discard child(h, "EDIT", $init.s.refreshMin, WS_TABSTOP or ES_NUMBER or ES_AUTOHSCROLL, C, 50, 80, 24,
                IDC_REFRESH, WS_EX_CLIENTEDGE)
  label(h, "Theme", L, 84, 270)
  let combo = child(h, "COMBOBOX", "", WS_TABSTOP or CBS_DROPDOWNLIST, C, 84, 120, 120, IDC_THEME)
  for choice in ["System", "Dark", "Light"]:
    var w = toWz(choice)
    SendMessageW(combo, CB_ADDSTRING, 0, cast[LPARAM](wp(w)))
  SendMessageW(combo, CB_SETCURSEL, WPARAM(ord(init.s.theme)), 0)
  let check = child(h, "BUTTON", "Use the feeddaemon when it runs", WS_TABSTOP or BS_AUTOCHECKBOX, L, 118, 400, 22,
                    IDC_DAEMON)
  SendMessageW(check, BM_SETCHECK, WPARAM(if init.never: BST_UNCHECKED else: BST_CHECKED), 0)
  label(h, "Feeds (one per line: Name | URL)", L, 152, 400)
  let feeds = child(h, "EDIT", init.feeds.replace("\n", "\r\n"),
                    WS_TABSTOP or WS_VSCROLL or WS_HSCROLL or ES_MULTILINE or ES_AUTOVSCROLL or ES_AUTOHSCROLL or
                    ES_WANTRETURN, L, 176, W - 2 * L, H - 176 - 56, IDC_FEEDS, WS_EX_CLIENTEDGE)
  SendMessageW(feeds, EM_SETLIMITTEXT, 0, 0)
  discard child(h, "BUTTON", "Save", WS_TABSTOP or BS_DEFPUSHBUTTON, W - L - 2 * 88 - 8, H - 44, 88, 28, IDOK)
  discard child(h, "BUTTON", "Cancel", WS_TABSTOP, W - L - 88, H - 44, 88, 28, IDCANCEL)
  if activated: discard DeactivateActCtx(0, cookie)

proc dlgProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    build(h)
    return 0
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IDOK: save()
    of IDCANCEL: closeDialog()
    else: discard
    return 0
  of WM_CLOSE:
    closeDialog()
    return 0
  of WM_DESTROY:
    if dlg == h: dlg = 0
    return 0
  else: discard
  DefWindowProcW(h, msg, wParam, lParam)

proc settingsMessage*(message: var MSG): bool =
  ## For the message loop: Tab, Enter and Esc inside the settings window. True when the message was handled.
  dlg != 0 and IsDialogMessageW(dlg, addr message) != 0

proc openSettings*(owner: HWND, scale: float32, cur: Settings, feedsText: string, daemonNever: bool,
                   onSave: SaveHandler) =
  if dlg != 0:
    SetForegroundWindow(dlg)
    return
  handler = onSave
  dpi = scale
  init = (cur, feedsText, daemonNever)
  ensureVisualStyles()
  if font == 0:
    var face = toWz("Segoe UI")
    font = CreateFontW(-px(12), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, wp(face))
  var cls = toWz("GlanceNewsSettings")
  var windowClass: WNDCLASSEXW
  if GetClassInfoExW(GetModuleHandleW(nil), wp(cls), addr windowClass) == 0:
    windowClass.cbSize = sizeof(windowClass).UINT
    windowClass.lpfnWndProc = dlgProc
    windowClass.hInstance = GetModuleHandleW(nil)
    windowClass.hCursor = LoadCursor(0, IDC_ARROW)
    windowClass.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
    windowClass.lpszClassName = wp(cls)
    RegisterClassExW(addr windowClass)
  let style = DWORD(WS_CAPTION or WS_SYSMENU or WS_POPUP)
  var rect = RECT(left: 0, top: 0, right: px(W), bottom: px(H))
  AdjustWindowRectEx(addr rect, style, FALSE, WS_EX_DLGMODALFRAME)
  let windowWidth = rect.right - rect.left
  let windowHeight = rect.bottom - rect.top
  # centred on the monitor the widget is on
  var monitorInfo = MONITORINFO(cbSize: sizeof(MONITORINFO).DWORD)
  GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), addr monitorInfo)
  let x = (monitorInfo.rcWork.left + monitorInfo.rcWork.right - windowWidth) div 2
  let y = (monitorInfo.rcWork.top + monitorInfo.rcWork.bottom - windowHeight) div 2
  var title = toWz("GlanceNews – Settings")
  # no owner: an owned window would sit in the widget's topmost band and could not be put behind other windows
  dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, wp(cls), wp(title), style, x, y, windowWidth, windowHeight, 0, 0,
                        GetModuleHandleW(nil), nil)
  if dlg == 0: return
  ShowWindow(dlg, SW_SHOW)
  SetForegroundWindow(dlg)
  SetFocus(GetDlgItem(dlg, IDC_ROTATE))
