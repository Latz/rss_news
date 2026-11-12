## "Feed source" window: own fetching, the local feeddaemon, or an external one (address, token, untrusted certificate),
## with "Test connection" and "Request access" (feedpair: the daemon shows a code, the user allows it on the server and
## the token arrives by itself). A plain Win32 window with standard controls; the network calls run on a background
## thread and report back with a posted message, so the window never blocks.
import std/[os, strutils, atomics]
import winim/lean
from feedbackend import DaemonSetting, dsAuto, dsNever, dsRemote
import feedpair
import store, daemonfeed

type
  DaemonChoice* = object
    setting*: DaemonSetting
    url*, token*: string
    insecure*: bool
  SaveHandler* = proc (choice: DaemonChoice) {.nimcall.}

  Job = tuple[pair: bool, url, token: string, insecure: bool, hwnd: int]

const
  IdcOwn = 301
  IdcLocal = 302
  IdcRemote = 303
  IdcUrl = 304
  IdcToken = 305
  IdcInsecure = 306
  IdcTest = 307
  IdcPair = 308
  IdcStatus = 309
  WmJob = WM_APP + 20        ## the background job has news (status text and maybe a token) in `news`
  W = 470                    ## client size in DIPs
  H = 352

var
  dlg: HWND
  handler: SaveHandler
  font: HFONT
  actCtx: HANDLE = INVALID_HANDLE_VALUE
  dpi = 1'f32
  news: Channel[tuple[status, token: string]]
  worker: Thread[Job]
  workerStarted = false
  workerBusy: Atomic[bool]
  cancelJob: Atomic[bool]    ## the window closed: a running access request stops waiting

news.open()

proc windowText(h: HWND): string =
  let n = GetWindowTextLengthW(h)
  if n <= 0: return ""
  var buf = newSeq[uint16](n + 1)
  let got = GetWindowTextW(h, cast[LPWSTR](addr buf[0]), n + 1)
  let bytes = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](addr buf[0]), got, nil, 0, nil, nil)
  result = newString(bytes)
  if bytes > 0:
    discard WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](addr buf[0]), got, cast[LPSTR](addr result[0]), bytes, nil, nil)

proc setText(id: int, text: string) =
  if dlg != 0: SetWindowTextW(GetDlgItem(dlg, int32(id)), +$text)

proc checked(id: int): bool = SendMessageW(GetDlgItem(dlg, int32(id)), BM_GETCHECK, 0, 0) == BST_CHECKED

proc ensureVisualStyles() =
  ## Common controls 6 (themed buttons and edits) without a manifest in the exe: activate shell32's own manifest
  ## (resource 124) while the controls are created.
  if actCtx != INVALID_HANDLE_VALUE: return
  var source = +$(getEnv("SystemRoot", "C:\\Windows") / "System32" / "shell32.dll")
  var context = ACTCTXW(cbSize: sizeof(ACTCTXW).ULONG, lpSource: source,
                        dwFlags: ACTCTX_FLAG_RESOURCE_NAME_VALID, lpResourceName: MAKEINTRESOURCEW(124))
  actCtx = CreateActCtxW(addr context)

proc px(value: int): int32 = int32(float32(value) * dpi + 0.5)

proc child(parent: HWND, cls, text: string, style: DWORD, x, y, w, h: int, id = 0, exStyle: DWORD = 0): HWND =
  result = CreateWindowExW(exStyle, +$cls, +$text, WS_CHILD or WS_VISIBLE or style, px(x), px(y), px(w), px(h),
                           parent, HMENU(id), GetModuleHandleW(nil), nil)
  SendMessageW(result, WM_SETFONT, WPARAM(font), TRUE)

proc enableRemoteFields() =
  let on = checked(IdcRemote)
  for id in [IdcUrl, IdcToken, IdcInsecure, IdcTest, IdcPair]: EnableWindow(GetDlgItem(dlg, int32(id)), WINBOOL(on))

proc jobMain(job: Job) {.thread.} =
  proc tell(status: string, token = "") =
    news.send((status, token))
    discard PostMessageW(HWND(job.hwnd), WmJob, 0, 0)
  if not job.pair:
    let reason = checkRemote(job.url, job.token, job.insecure)
    tell(if reason.len == 0: "Connection ok." else: "No connection: " & reason)
  else:
    let started = pairStart(remoteCall, job.url, job.insecure, DaemonAppId, getEnv("COMPUTERNAME", "Windows PC"))
    if started.error.len > 0:
      tell("Request failed: " & started.error)
    else:
      tell("Code " & started.code & ": allow this request on the server (feeddaemonctl). Waiting ...")
      var errors = 0
      while not cancelJob.load():
        sleep(2000)
        if cancelJob.load(): break
        let check = pairCheck(remoteCall, job.url, job.insecure, started.requestId)
        case check.state
        of "pending": discard
        of "approved":
          tell("Access granted. Save to connect.", check.token)
          break
        of "denied":
          tell("The request was denied on the server.")
          break
        of "expired":
          tell("The request expired. Please ask again.")
          break
        else:
          inc errors
          if errors >= 5:
            tell("No answer from the daemon: " & check.error)
            break
  workerBusy.store(false)

proc startJob(pair: bool) =
  let url = normalizeDaemonUrl(windowText(GetDlgItem(dlg, IdcUrl)))
  if url.len == 0:
    setText(IdcStatus, "Enter the address of the external feeddaemon first.")
    return
  if workerBusy.load():
    setText(IdcStatus, "Still busy with the previous request ...")
    return
  if workerStarted: joinThread(worker)   # finished: its busy flag is down
  workerBusy.store(true)
  cancelJob.store(false)
  createThread(worker, jobMain, (pair, url, windowText(GetDlgItem(dlg, IdcToken)).strip(), checked(IdcInsecure), int(dlg)))
  workerStarted = true
  setText(IdcStatus, if pair: "Asking the daemon for access ..." else: "Testing ...")

proc closeDialog() =
  cancelJob.store(true)
  if dlg != 0:
    let dialog = dlg
    dlg = 0
    DestroyWindow(dialog)

proc save() =
  var choice = DaemonChoice(setting: dsAuto, url: normalizeDaemonUrl(windowText(GetDlgItem(dlg, IdcUrl))),
                            token: windowText(GetDlgItem(dlg, IdcToken)).strip(), insecure: checked(IdcInsecure))
  if checked(IdcOwn): choice.setting = dsNever
  elif checked(IdcRemote):
    if choice.url.len == 0:
      setText(IdcStatus, "Enter the address of the external feeddaemon.")
      return
    choice.setting = dsRemote
  closeDialog()
  if handler != nil: handler(choice)

proc build(h: HWND, current: DaemonChoice) =
  var cookie: ULONG_PTR
  let activated = actCtx != INVALID_HANDLE_VALUE and ActivateActCtx(actCtx, addr cookie) != 0
  const L = 16
  const F = 130              ## left edge of the remote fields
  let own = child(h, "BUTTON", "Own fetching (StoryArc fetches the feeds itself)", WS_TABSTOP or WS_GROUP or
                  BS_AUTORADIOBUTTON, L, 14, W - 2 * L, 22, IdcOwn)
  let local = child(h, "BUTTON", "Local feeddaemon (used when it runs, own fetching otherwise)", BS_AUTORADIOBUTTON,
                    L, 40, W - 2 * L, 22, IdcLocal)
  let remote = child(h, "BUTTON", "External feeddaemon (e.g. on a Linux server)", BS_AUTORADIOBUTTON,
                     L, 66, W - 2 * L, 22, IdcRemote)
  let selectedRadio = case current.setting
                      of dsNever: own
                      of dsRemote: remote
                      else: local
  SendMessageW(selectedRadio, BM_SETCHECK, BST_CHECKED, 0)
  discard child(h, "STATIC", "Address", 0, L + 20, 103, F - L - 24, 20)
  discard child(h, "EDIT", current.url, WS_TABSTOP or WS_GROUP or ES_AUTOHSCROLL, F, 100, W - F - L, 24, IdcUrl,
                WS_EX_CLIENTEDGE)
  discard child(h, "STATIC", "Token", 0, L + 20, 135, F - L - 24, 20)
  discard child(h, "EDIT", current.token, WS_TABSTOP or ES_AUTOHSCROLL or ES_PASSWORD, F, 132, W - F - L, 24, IdcToken,
                WS_EX_CLIENTEDGE)
  let insecure = child(h, "BUTTON", "Accept an untrusted certificate (self-signed)", WS_TABSTOP or BS_AUTOCHECKBOX,
                       F, 162, W - F - L, 22, IdcInsecure)
  SendMessageW(insecure, BM_SETCHECK, WPARAM(if current.insecure: BST_CHECKED else: BST_UNCHECKED), 0)
  discard child(h, "BUTTON", "Test connection", WS_TABSTOP, F, 192, 130, 28, IdcTest)
  discard child(h, "BUTTON", "Request access", WS_TABSTOP, F + 140, 192, 130, 28, IdcPair)
  discard child(h, "STATIC", "Without a token: \"Request access\" shows a code to allow on the server.", 0,
                F, 228, W - F - L, 48, IdcStatus)
  discard child(h, "BUTTON", "Save", WS_TABSTOP or BS_DEFPUSHBUTTON, W - L - 2 * 88 - 8, H - 44, 88, 28, IDOK)
  discard child(h, "BUTTON", "Cancel", WS_TABSTOP, W - L - 88, H - 44, 88, 28, IDCANCEL)
  if activated: discard DeactivateActCtx(0, cookie)

var initial: DaemonChoice

proc dlgProc(h: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CREATE:
    dlg = h
    build(h, initial)
    enableRemoteFields()
    return 0
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IDOK: save()
    of IDCANCEL: closeDialog()
    of IdcOwn, IdcLocal, IdcRemote: enableRemoteFields()
    of IdcTest: startJob(pair = false)
    of IdcPair: startJob(pair = true)
    else: discard
    return 0
  of WmJob:
    while true:
      let (ok, item) = news.tryRecv()
      if not ok: break
      setText(IdcStatus, item.status)
      if item.token.len > 0: setText(IdcToken, item.token)
    return 0
  of WM_CLOSE:
    closeDialog()
    return 0
  of WM_DESTROY:
    if dlg == h: dlg = 0
    return 0
  else: discard
  DefWindowProcW(h, msg, wParam, lParam)

proc daemonDialogMessage*(message: var MSG): bool =
  ## For the message loop: Tab, Enter and Esc inside the window. True when the message was handled.
  dlg != 0 and IsDialogMessageW(dlg, addr message) != 0

proc openDaemonDialog*(owner: HWND, scale: float32, current: DaemonChoice, onSave: SaveHandler) =
  if dlg != 0:
    SetForegroundWindow(dlg)
    return
  while news.tryRecv().dataAvailable: discard   # news of a request from an earlier, closed window
  handler = onSave
  dpi = scale
  initial = current
  ensureVisualStyles()
  if font == 0:
    font = CreateFontW(-px(12), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                       CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, +$"Segoe UI")
  let className = +$"StoryArcFeedSource"
  var windowClass: WNDCLASSEXW
  if GetClassInfoExW(GetModuleHandleW(nil), className, addr windowClass) == 0:
    windowClass.cbSize = sizeof(windowClass).UINT
    windowClass.lpfnWndProc = dlgProc
    windowClass.hInstance = GetModuleHandleW(nil)
    windowClass.hCursor = LoadCursor(0, IDC_ARROW)
    windowClass.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
    windowClass.lpszClassName = className
    RegisterClassExW(addr windowClass)
  let style = DWORD(WS_CAPTION or WS_SYSMENU or WS_POPUP)
  var rect = RECT(left: 0, top: 0, right: px(W), bottom: px(H))
  AdjustWindowRectEx(addr rect, style, FALSE, WS_EX_DLGMODALFRAME)
  let windowWidth = rect.right - rect.left
  let windowHeight = rect.bottom - rect.top
  var ownerRect: RECT
  GetWindowRect(owner, addr ownerRect)
  let x = (ownerRect.left + ownerRect.right - windowWidth) div 2
  let y = (ownerRect.top + ownerRect.bottom - windowHeight) div 2
  discard CreateWindowExW(WS_EX_DLGMODALFRAME, className, +$"StoryArc - Feed source", style, x, y, windowWidth,
                          windowHeight, owner, 0, GetModuleHandleW(nil), nil)
  if dlg == 0: return
  ShowWindow(dlg, SW_SHOW)
  SetForegroundWindow(dlg)
