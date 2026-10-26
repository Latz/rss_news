## Windows side of the platform interface that common/src/entitymesh (app, worker) imports by name: UI-thread
## messages (posted to the window), timers, redraw requests, URLs, the worker's wake-up event, the watch on the matrix
## folder and the switches that differ from Linux (blur-behind glass).
import std/[os, strutils]
import winim/lean
import winim/inc/shellapi
import feedbackend
import entitymesh/uitypes

const
  glassAvailable* = true        ## blur-behind (Windows 10/11), see glass.nim
  WM_NEW_DATA* = WM_APP + 1     ## the worker has something for the UI (worker.pollUi)

var
  gHwnd*: HWND
  gScale* = 1'f32               ## DPI scale of the window (1 = 96 dpi)
  wakeEvent: HANDLE
  dirWatch: HANDLE = INVALID_HANDLE_VALUE

proc postUi*() =
  ## Callable from any thread.
  discard PostMessageW(gHwnd, WM_NEW_DATA, 0, 0)

proc setTimer*(id, milliseconds: int) = discard SetTimer(gHwnd, UINT_PTR(id), UINT(milliseconds), nil)   ## one shot: the window code kills it when it fires
proc killTimer*(id: int) = discard KillTimer(gHwnd, UINT_PTR(id))

proc requestRedraw*() = InvalidateRect(gHwnd, nil, FALSE)

var
  gGetTheme*: proc (): int {.nimcall.}               ## the theme choice: 0 automatic, 1 light, 2 dark (set by app.nim)
  gSetTheme*: proc (mode: int) {.nimcall.}           ## changes and saves it
  gIsDark*: proc (): bool {.nimcall.}                ## the theme in effect

proc DwmSetWindowAttribute(h: HWND, a: DWORD, p: pointer, size: DWORD): HRESULT
  {.stdcall, dynlib: "dwmapi.dll", importc.}
proc setTitleDark*(dark: bool) =
  ## The caption bar of the window follows the theme in effect (DWMWA_USE_IMMERSIVE_DARK_MODE).
  var flag: DWORD = if dark: 1 else: 0
  discard DwmSetWindowAttribute(gHwnd, 20, addr flag, 4)

var gHand*: bool                                   ## the pointing-hand cursor is wanted (WM_SETCURSOR keeps it)
proc setHandCursor*(hand: bool) =
  gHand = hand
  discard SetCursor(LoadCursorW(0, if hand: IDC_HAND else: IDC_ARROW))

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):   # feed data is untrusted: never ShellExecute other schemes
    discard ShellExecuteW(0, "open", url, nil, nil, SW_SHOWNORMAL)

proc requestAttention*() =
  ## The taskbar button flashes until the window comes to the front (nothing while it is in front).
  var flashInfo = FLASHWINFO(cbSize: UINT(sizeof(FLASHWINFO)), hwnd: gHwnd, dwFlags: FLASHW_TRAY or FLASHW_TIMERNOFG)
  discard FlashWindowEx(addr flashInfo)

proc trimMemory*() =
  ## The layout sleeps: hand the pages that are not needed while idle back to the system.
  discard SetProcessWorkingSetSize(GetCurrentProcess(), cast[SIZE_T](-1), cast[SIZE_T](-1))

# ---- ingest worker ------------------------------------------------------------------------------
proc workerInit*() = wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)
proc workerWake*() = discard SetEvent(wakeEvent)

proc watchDir*(dir: string) =
  ## Worker thread: from now on a change of a file in `dir` ends workerSleep with wkDir.
  if dir.len == 0 or not dirExists(dir): return
  dirWatch = FindFirstChangeNotificationW(newWideCString(dir), FALSE, FILE_NOTIFY_CHANGE_LAST_WRITE or FILE_NOTIFY_CHANGE_SIZE)

proc workerSleep*(milliseconds: int, push: int): WakeKind =
  ## Sleeps until woken, the watched folder changes, the daemon's delivery event (`push` <> 0) signals or `ms` passed.
  var handles: array[3, HANDLE]
  var kinds: array[3, WakeKind]
  var n = 1
  handles[0] = wakeEvent
  kinds[0] = wkOther
  if dirWatch != INVALID_HANDLE_VALUE:
    handles[n] = dirWatch
    kinds[n] = wkDir
    inc n
  if push != 0:
    handles[n] = cast[HANDLE](push)
    kinds[n] = wkPush
    inc n
  let which = WaitForMultipleObjects(DWORD(n), addr handles[0], FALSE, DWORD(milliseconds))
  if which >= WAIT_OBJECT_0 and which < WAIT_OBJECT_0 + DWORD(n):
    result = kinds[int(which - WAIT_OBJECT_0)]
    if result == wkDir: discard FindNextChangeNotification(dirWatch)
  else: result = wkOther

proc workerSettle*(milliseconds: int) =
  ## Sleeps `ms` or until a command wakes the worker.
  discard WaitForSingleObject(wakeEvent, DWORD(milliseconds))

proc backendPush*(feedBackend: FeedBackend): int = int(feedBackend.wakeHandle())

proc inboxMode*(autoBackend: AutoBackend): bool = autoBackend.daemonBackend.isRemote
  ## An external daemon delivers its articles with the call; the local one writes into feeds.db.
