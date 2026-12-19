## Linux side of the platform interface that common/src/app.nim imports by name: the GTK 4 window, repaint,
## UI-thread messages, timers, URL opening, clipboard and a few process helpers.
import std/[os, times, tables, strutils]
import gtk4, gtkextra
import uitypes

const DefaultFont* = "Monospace"

var
  gWindow*, gArea*: pointer
  gUiHandler*: proc (m: UiMsg) {.nimcall.}       ## set by the window code: runs on the UI thread
  gTimerHandler*: proc (id: int) {.nimcall.}
  gMods*: uint32                                 ## modifier state of the latest input event
  timers: Table[int, cuint]

let startTime = epochTime()

proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}

proc titleBar*(dark: bool, rgb: uint32) = discard   ## GTK draws its own header bar

proc invalidate*() =
  if gArea != nil: gtk_widget_queue_draw(gArea)

proc uiCallback(data: pointer): gboolean {.cdecl.} =
  ## Runs on the UI thread: a worker (fetch, AI, link, daemon test) has a result.
  let index = cast[int](data) - 1
  if index >= ord(UiMsg.low) and index <= ord(UiMsg.high) and gUiHandler != nil: gUiHandler(UiMsg(index))
  FalseC

proc postUi*(message: UiMsg) =
  ## Callable from any thread.
  discard g_idle_add(uiCallback, cast[pointer](ord(message) + 1))

proc uiNotify*(target: int, msg: uint32) {.nimcall, gcsafe.} =
  discard target
  postUi(UiMsg(msg))

proc timerCallback(data: pointer): gboolean {.cdecl.} =
  if gTimerHandler != nil: gTimerHandler(cast[int](data))
  TrueC     # killTimer removes the one-shot ones

proc killTimer*(id: int) =
  if id in timers:
    discard g_source_remove(timers[id])
    timers.del id

proc setTimer*(id, milliseconds: int) =
  killTimer(id)
  timers[id] = g_timeout_add(milliseconds.cuint, timerCallback, cast[pointer](id))

proc quitApp*() =
  if gWindow != nil: gtk_window_close(gWindow)

proc openUrl*(url: string) =
  if url.startsWith("http://") or url.startsWith("https://"):
    discard g_app_info_launch_default_for_uri(url.cstring, nil, nil)

proc toClipboard*(text: string) =
  if gArea != nil: gdk_clipboard_set_text(gtk_widget_get_clipboard(gArea), text.cstring)

proc ctrlDown*(): bool = (gMods and GdkControlMask) != 0
proc shiftDown*(): bool = (gMods and GdkShiftMask) != 0

proc trimMemory*() = discard malloc_trim(0)

proc sinceStartMs*(): int64 = int64((epochTime() - startTime) * 1000)

proc clientSize*(): (float32, float32) =
  if gArea == nil: (1500'f32, 900'f32)
  else: (gtk_widget_get_width(gArea).float32, gtk_widget_get_height(gArea).float32)

proc preferGpu*() = discard      ## `--gpu` only matters for Direct2D

proc initConfigDir*(): string =
  ## feeds.txt, cache and the other files: $XDG_CONFIG_HOME/signalgrid (default ~/.config/signalgrid)
  let base = getEnv("XDG_CONFIG_HOME", getHomeDir() / ".config")
  result = base / "signalgrid"
  createDir(result)
