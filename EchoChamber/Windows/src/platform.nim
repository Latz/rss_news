## Windows side of the platform interface that common/src (app, worker, aiclient, ...) imports by name: data directory,
## UI-thread messages (posted to the window), timers, URLs, the worker's wake-up event and the switches that differ
## from Linux (blur-behind glass, drawn settings window).
import winim/lean
import winim/inc/shellapi
import std/[os, strutils]
import feedbackend
import uitypes

const
  glassAvailable* = true        ## blur-behind (Windows 10/11), see glass.nim
  nativeSettings* = false       ## the settings window is drawn by app.nim
  uiMsgBase = WM_APP + 1        ## ueNewData .. ueDaemonTest = WM_APP + 1 .. + 5

var
  gHwnd*: HWND
  wakeEvent: HANDLE

proc appDataDir*(): string = getConfigDir() / "echochamber"      ## %APPDATA%\echochamber (ECHOCHAMBER_DATA is handled by config.dataFile)

proc uiMsgOf*(msg: UINT): (bool, UiEvent) =
  let k = int(msg) - uiMsgBase
  if k >= ord(UiEvent.low) and k <= ord(UiEvent.high): (true, UiEvent(k)) else: (false, ueNewData)

proc postUi*(e: UiEvent) =
  ## Callable from any thread.
  discard PostMessageW(gHwnd, UINT(uiMsgBase + ord(e)), 0, 0)

proc setTimer*(id, ms: int) = discard SetTimer(gHwnd, UINT_PTR(id), UINT(ms), nil)   ## one shot: the window code kills it when it fires
proc killTimer*(id: int) = discard KillTimer(gHwnd, UINT_PTR(id))

proc requestRedraw*() = InvalidateRect(gHwnd, nil, FALSE)
proc requestQuit*() = discard PostMessageW(gHwnd, WM_CLOSE, 0, 0)
proc openSettings*() = discard

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):   # feed data is untrusted: never ShellExecute other schemes
    discard ShellExecuteW(0, "open", url, nil, nil, SW_SHOWNORMAL)

# ---- ingest worker ------------------------------------------------------------------------------
proc workerInit*() = wakeEvent = CreateEventW(nil, FALSE, FALSE, nil)
proc workerWake*() = discard SetEvent(wakeEvent)

proc workerSleep*(ms: int, push: int): bool =
  ## Sleeps until woken or `ms` passed; with a daemon delivery event (`push` <> 0) also until that signals (true).
  if push == 0:
    discard WaitForSingleObject(wakeEvent, DWORD(ms))
    return false
  var hs = [wakeEvent, cast[HANDLE](push)]
  WaitForMultipleObjects(2, addr hs[0], FALSE, DWORD(ms)) == WAIT_OBJECT_0 + 1

proc backendPush*(b: FeedBackend): int = int(b.wakeHandle())

proc inboxMode*(a: AutoBackend): bool = a.daemonBackend.isRemote
  ## An external daemon delivers its articles with the call; the local one writes into matrix.db.
