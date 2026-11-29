## Linux side of the platform interface that common/src/entitymesh (app, worker) imports by name: timers and
## UI-thread messages (GLib main loop), redraw requests, URLs, the worker's wake-up pipe, the watch on the matrix
## folder (inotify) and the few switches that differ from Windows (no glass).
import std/[os, posix, tables, strutils, inotify]
import gtk4
import feedbackend
import entitymesh/uitypes

const
  glassAvailable* = false      ## no blur-behind window on Wayland/X11 in general: the window is opaque

var
  gUiHandler*: proc () {.nimcall.}                 ## set by the window code: runs on the UI thread (app.appUiMsg)
  gTimerHandler*: proc (id: int) {.nimcall.}
  gRedraw*: proc () {.nimcall.}                    ## queue a frame (the drawing area)
  timers: Table[int, cuint]
  wakePipe: array[2, cint]
  watchFd = -1.cint

proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}

proc requestRedraw*() =
  if gRedraw != nil: gRedraw()

var
  gGetTheme*: proc (): int {.nimcall.}               ## the theme choice: 0 automatic, 1 light, 2 dark (set by app.nim)
  gSetTheme*: proc (mode: int) {.nimcall.}           ## changes and saves it
  gIsDark*: proc (): bool {.nimcall.}                ## the theme in effect

proc setTitleDark*(dark: bool) =
  discard dark           ## GTK draws no caption of its own here

var gSetHand*: proc (on: bool) {.nimcall.}         ## switches the pointer cursor of the drawing area
proc setHandCursor*(hand: bool) =
  if gSetHand != nil: gSetHand(hand)

# ---- UI thread ----------------------------------------------------------------------------------
proc uiCallback(data: pointer): gboolean {.cdecl.} =
  ## Runs on the UI thread: the worker has something.
  discard data
  if gUiHandler != nil: gUiHandler()
  FalseC

proc postUi*() =
  ## Callable from any thread.
  discard g_idle_add(uiCallback, nil)

proc killTimer*(id: int) =
  if id in timers:
    discard g_source_remove(timers[id])
    timers.del id

proc timerCallback(data: pointer): gboolean {.cdecl.} =
  let id = cast[int](data)
  timers.del id                           # one shot: this source ends with FalseC
  if gTimerHandler != nil: gTimerHandler(id)
  FalseC

proc setTimer*(id, milliseconds: int) =
  ## One shot; setting it again restarts it.
  killTimer(id)
  timers[id] = g_timeout_add(milliseconds.cuint, timerCallback, cast[pointer](id))

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):   # feed data is untrusted: never launch other schemes
    discard g_app_info_launch_default_for_uri(url.cstring, nil, nil)

proc requestAttention*() = discard                  ## GTK 4 has no urgency hint any more: the badge in the header says it

proc trimMemory*() =
  ## The layout sleeps: give the freed heap back to the system.
  discard malloc_trim(0)

# ---- ingest worker ------------------------------------------------------------------------------
proc workerInit*() =
  if pipe(wakePipe) == 0:
    for descriptor in wakePipe:
      discard fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) or O_NONBLOCK)

proc workerWake*() =
  ## From any thread: the worker has something to do.
  var flag = 1'u8
  discard write(wakePipe[1], addr flag, 1)

proc drain(descriptor: cint) =
  var buf: array[256, byte]
  while read(descriptor, addr buf[0], buf.len) > 0: discard

proc watchDir*(dir: string) =
  ## Worker thread: from now on a change of a file in `dir` ends workerSleep with wkDir.
  if dir.len == 0 or not dirExists(dir): return
  let descriptor = inotify_init1(O_NONBLOCK)
  if descriptor < 0: return
  if inotify_add_watch(descriptor, dir.cstring, IN_MODIFY or IN_CREATE or IN_MOVED_TO) < 0:
    discard close(descriptor)
    return
  watchFd = descriptor

proc workerSleep*(milliseconds: int, push: int): WakeKind =
  ## Sleeps until woken, the watched folder changes, the daemon's push connection (`push`, a file descriptor,
  ## 0 = none) has something, or `ms` passed. wkPush: the caller drains it with pollSoon (a heartbeat is not news).
  var fds = [TPollfd(fd: wakePipe[0], events: POLLIN), TPollfd(fd: watchFd, events: POLLIN), TPollfd(fd: push.cint, events: POLLIN)]
  if watchFd < 0: fds[1].fd = -1                  # poll skips negative descriptors
  if push <= 0: fds[2].fd = -1
  discard poll(addr fds[0], 3, milliseconds.cint)
  drain(wakePipe[0])
  if watchFd >= 0 and (fds[1].revents and POLLIN) != 0:
    drain(watchFd)
    return wkDir
  if push > 0 and (fds[2].revents and POLLIN) != 0: return wkPush
  wkOther

proc workerSettle*(milliseconds: int) =
  ## Sleeps `ms` or until a command wakes the worker.
  var fds = [TPollfd(fd: wakePipe[0], events: POLLIN)]
  discard poll(addr fds[0], 1, milliseconds.cint)
  drain(wakePipe[0])

proc backendPush*(feedBackend: FeedBackend): int = int(feedBackend.wakeHandle())

proc inboxMode*(autoBackend: AutoBackend): bool =
  discard autoBackend
  result = true
  ## The Linux daemon has no feeds.db: local or remote, its articles arrive with the call (takeRemoteArticles).
