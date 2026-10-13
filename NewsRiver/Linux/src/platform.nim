## Linux side of the platform interface that common/src/app.nim imports by name: data directory, UI-thread messages
## (GLib main loop), timers, URL opening and the few process helpers.
import std/[os, strutils, tables]
import gtk4
import feedlink, feedsdb
import uitypes

const daemonReadsDb* = false   ## the Linux daemon has no feeds.db: the pulled articles come with the link event

var
  gUiHandler*: proc (m: UiMsg) {.nimcall.}       ## set by the window code: runs on the UI thread
  gTimerHandler*: proc (id: int) {.nimcall.}
  gAfterEvent*: proc () {.nimcall.}              ## runs after each UI-thread message/timer (schedules the next frame)
  timers: Table[int, cuint]

proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}

proc dataDir*(): string =
  ## $NEWSRIVER_DATA, else $XDG_DATA_HOME/newsriver (default ~/.local/share/newsriver)
  result = getEnv("NEWSRIVER_DATA", getEnv("XDG_DATA_HOME", getHomeDir() / ".local" / "share") / "newsriver")
  try: createDir(result)
  except OSError: discard

proc uiCallback(data: pointer): gboolean {.cdecl.} =
  ## Runs on the UI thread: a worker (fetch, link) has a result.
  let m = cast[int](data) - 1
  if m >= ord(UiMsg.low) and m <= ord(UiMsg.high) and gUiHandler != nil:
    gUiHandler(UiMsg(m))
    if gAfterEvent != nil: gAfterEvent()
  FalseC

proc postUi*(m: UiMsg) =
  ## Callable from any thread.
  discard g_idle_add(uiCallback, cast[pointer](ord(m) + 1))

proc killTimer*(id: int) =
  if id in timers:
    discard g_source_remove(timers[id])
    timers.del id

proc timerCallback(data: pointer): gboolean {.cdecl.} =
  let id = cast[int](data)
  if gTimerHandler != nil: gTimerHandler(id)
  if gAfterEvent != nil: gAfterEvent()
  if id in timers: TrueC else: FalseC    # the handler may have killed it

proc setTimer*(id, ms: int) =
  ## Repeats until killTimer(id).
  killTimer(id)
  timers[id] = g_timeout_add(ms.cuint, timerCallback, cast[pointer](id))

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    discard g_app_info_launch_default_for_uri(url.cstring, nil, nil)

proc trimMemory*() =
  ## Return freed heap to the OS.
  GC_fullCollect()
  discard malloc_trim(0)

proc uiNotify(target: int, msg: uint32) {.nimcall, gcsafe.} = postUi(UiMsg(msg))

proc linkTarget*(cfg: var LinkConfig) =
  ## The feedlink thread wakes the UI with umFeedLink.
  cfg.msg = uint32(ord(umFeedLink))
  cfg.notify = uiNotify

proc daemonRows*(ev: LinkEvent, lastRowid: var int64): seq[DbArticle] =
  ## What the daemon delivered: its articles come with the event.
  ev.articles
