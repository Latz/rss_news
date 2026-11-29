## Linux side of the platform interface that common/src (app, worker, aiclient, ...) imports by name: data directory,
## UI-thread messages (GLib main loop), timers, URLs, the worker's wake-up pipe and the few switches that differ
## from Windows (no glass, native settings window).
import std/[os, posix, strutils, tables]
import gtk4
import feedbackend
import uitypes

const
  glassAvailable* = false      ## no blur-behind window on Wayland/X11 in general: the window is opaque
  nativeSettings* = true       ## the settings window is a GTK dialog (settingsdlg.nim), not drawn by app.nim

var
  gUiHandler*: proc (e: UiEvent) {.nimcall.}       ## set by the window code: runs on the UI thread
  gTimerHandler*: proc (id: int) {.nimcall.}
  gAfterEvent*: proc () {.nimcall.}                ## runs after each UI-thread message/timer (schedules the next frame)
  gRedraw*: proc () {.nimcall.}                    ## queue a frame (the drawing area)
  gQuit*: proc () {.nimcall.}                      ## "Quit" of the menu
  gOpenSettings*: proc () {.nimcall.}              ## "Settings" of the menu
  timers: Table[int, cuint]
  wakePipe: array[2, cint]

proc appDataDir*(): string =
  ## $XDG_DATA_HOME/echochamber (default ~/.local/share/echochamber); ECHOCHAMBER_DATA is handled by config.dataFile.
  result = getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share") / "echochamber"

proc requestRedraw*() =
  if gRedraw != nil: gRedraw()

proc requestQuit*() =
  if gQuit != nil: gQuit()

proc openSettings*() =
  if gOpenSettings != nil: gOpenSettings()

# ---- UI thread ----------------------------------------------------------------------------------
proc uiCallback(data: pointer): gboolean {.cdecl.} =
  ## Runs on the UI thread: a worker has a result.
  let index = cast[int](data) - 1
  if index >= ord(UiEvent.low) and index <= ord(UiEvent.high) and gUiHandler != nil:
    gUiHandler(UiEvent(index))
    if gAfterEvent != nil: gAfterEvent()
  FalseC

proc postUi*(event: UiEvent) =
  ## Callable from any thread.
  discard g_idle_add(uiCallback, cast[pointer](ord(event) + 1))

proc killTimer*(id: int) =
  if id in timers:
    discard g_source_remove(timers[id])
    timers.del id

proc timerCallback(data: pointer): gboolean {.cdecl.} =
  let id = cast[int](data)
  killTimer(id)                           # one-shot, like the Windows SetTimer + KillTimer pair
  if gTimerHandler != nil: gTimerHandler(id)
  if gAfterEvent != nil: gAfterEvent()
  FalseC

proc setTimer*(id, milliseconds: int) =
  ## One shot; setting it again restarts it.
  killTimer(id)
  timers[id] = g_timeout_add(milliseconds.cuint, timerCallback, cast[pointer](id))

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):   # feed data is untrusted: never launch other schemes
    discard g_app_info_launch_default_for_uri(url.cstring, nil, nil)

# ---- ingest worker ------------------------------------------------------------------------------
proc workerInit*() =
  if pipe(wakePipe) == 0:
    for descriptor in wakePipe:
      discard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) or O_NONBLOCK)

proc workerWake*() =
  ## From any thread: the worker has something to do.
  var flag = 1'u8
  discard write(wakePipe[1], addr flag, 1)

proc workerSleep*(milliseconds: int, push: int): bool =
  ## Sleeps until woken, the daemon's push connection (`push`, a file descriptor, 0 = none) has something, or `ms`
  ## passed. True = push: the caller drains it with pollSoon (a heartbeat is not news).
  var fds = [TPollfd(fd: wakePipe[0], events: POLLIN), TPollfd(fd: push.cint, events: POLLIN)]
  discard poll(addr fds[0], if push > 0: 2 else: 1, milliseconds.cint)
  var buf: array[64, byte]
  while read(wakePipe[0], addr buf[0], buf.len) > 0: discard
  push > 0 and (fds[1].revents and POLLIN) != 0

proc backendPush*(feedBackend: FeedBackend): int = int(feedBackend.wakeHandle())

proc inboxMode*(autoBackend: AutoBackend): bool =
  discard autoBackend
  result = true
  ## The Linux daemon has no feeds.db: local or remote, its articles arrive with the call (takeRemoteArticles).
