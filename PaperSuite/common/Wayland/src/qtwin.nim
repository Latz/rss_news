## The windows of the Wayland programs (papqt.h): numbered Qt windows whose events go to one Nim handler per window,
## timers, messages from worker threads, and the few dialogs a window procedure used (menu, question, clipboard).
## `initQt` also installs the hooks of `uipost` (host.nim's PostMessage / SetTimer).
from std/hashes import hash
import std/[os, tables]
import uipost
import gfxqt/com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

const
  EvPaint* = 1
  EvResize* = 2
  EvKey* = 3            ## a: virtual key (0 = none), b: Ctrl, c: Shift, text: typed characters
  EvMouseDown* = 4
  EvMouseDouble* = 5
  EvMouseUp* = 6
  EvMouseMove* = 7      ## a: left button held
  EvWheel* = 8          ## x: pointer x, b: pointer y, y: notches (+ = away from the user)
  EvLeave* = 9
  EvClose* = 10
  EvTimer* = 11         ## a: timer id
  EvPost* = 12          ## a: message
  EvRightUp* = 13
  EvTheme* = 14         ## the desktop's colour scheme changed
  ArrowCursor* = 0
  IBeamCursor* = 4
  HandCursor* = 13

type
  WinEvent* = object
    kind*, a*, b*, c*: int
    x*, y*: float32
    text*: string
  Handler* = proc (event: WinEvent)

{.push header: glue.}
proc pqInit(fn: proc (kind, win, a, b, c: cint, x, y: cdouble, text: cstring) {.cdecl.}, appId, appName: cstring) {.importcpp: "pq::init(@)".}
proc pqCreate(id, owner: cint, title: cstring, width, height, minWidth, minHeight: cint): cint {.importcpp: "pq::create(@)".}
proc pqWidget(id: cint): pointer {.importcpp: "pq::widget(@)".}
proc pqShow(id: cint, maximized: bool) {.importcpp: "pq::show(@)".}
proc pqInvalidate(id: cint) {.importcpp: "pq::invalidate(@)".}
proc pqRepaintNow(id: cint) {.importcpp: "pq::repaintNow(@)".}
proc pqSetTitle(id: cint, title: cstring) {.importcpp: "pq::setTitle(@)".}
proc pqSetEnabled(id: cint, on: bool) {.importcpp: "pq::setEnabled(@)".}
proc pqActivate(id: cint) {.importcpp: "pq::activate(@)".}
proc pqIsActive(id: cint): bool {.importcpp: "pq::isActive(@)".}
proc pqAlert(id: cint) {.importcpp: "pq::alert(@)".}
proc pqClose(id: cint) {.importcpp: "pq::close(@)".}
proc pqDestroy(id: cint) {.importcpp: "pq::destroy(@)".}
proc pqWidth(id: cint): cdouble {.importcpp: "pq::width(@)".}
proc pqHeight(id: cint): cdouble {.importcpp: "pq::height(@)".}
proc pqSetCursor(id, shape: cint) {.importcpp: "pq::setCursor(@)".}
proc pqStartTimer(id, timerId, ms: cint) {.importcpp: "pq::startTimer(@)".}
proc pqStopTimer(id, timerId: cint) {.importcpp: "pq::stopTimer(@)".}
proc pqPost(id: cint, msg: cuint) {.importcpp: "pq::post(@)".}
proc pqExec(): cint {.importcpp: "pq::exec()".}
proc pqQuit() {.importcpp: "pq::quit()".}
proc pqProcessEvents() {.importcpp: "pq::processEvents()".}
proc pqCtrlDown(): bool {.importcpp: "pq::ctrlDown()".}
proc pqSetClipboard(text: cstring) {.importcpp: "pq::setClipboard(@)".}
proc pqClipboardText(): cstring {.importcpp: "pq::clipboardText()".}
proc pqAskYesNo(owner: cint, title, text: cstring): bool {.importcpp: "pq::askYesNo(@)".}
proc pqErrorBox(title, text: cstring) {.importcpp: "pq::errorBox(@)".}
proc pqSaveGrab(id: cint, path: cstring): bool {.importcpp: "pq::saveGrab(@)".}
proc pqMenuBegin() {.importcpp: "pq::menuBegin()".}
proc pqMenuAdd(label: cstring, cmd: cint) {.importcpp: "pq::menuAdd(@)".}
proc pqMenuSeparator() {.importcpp: "pq::menuSeparator()".}
proc pqMenuExec(id: cint, x, y: cdouble): cint {.importcpp: "pq::menuExec(@)".}
{.pop.}
proc cFree(p: cstring) {.importc: "free", header: "<stdlib.h>".}

var
  handlers: Table[int, Handler]
  nextId = 1

proc dispatch(kind, win, a, b, c: cint, x, y: cdouble, text: cstring) {.cdecl.} =
  let handler = handlers.getOrDefault(win.int)
  if handler == nil: return
  handler(WinEvent(kind: kind.int, a: a.int, b: b.int, c: c.int, x: x.float32, y: y.float32,
                   text: (if text.isNil: "" else: $text)))

proc postFromAnyThread(hwnd: int, msg: uint32) {.nimcall, gcsafe.} = pqPost(cint(hwnd), cuint(msg))
proc timerOn(hwnd: HWND, id, milliseconds: int) {.nimcall.} = pqStartTimer(cint(hwnd), cint(id), cint(milliseconds))
proc timerOff(hwnd: HWND, id: int) {.nimcall.} = pqStopTimer(cint(hwnd), cint(id))

proc initQt*(appId, appName: string) =
  ## Once, before the first window: the application object and the hooks host.nim posts and times through.
  pqInit(dispatch, appId.cstring, appName.cstring)
  postHook = postFromAnyThread
  timerHook = timerOn
  killTimerHook = timerOff

proc createWin*(title: string, width, height, minWidth, minHeight: int, handler: Handler, owner = 0): int =
  ## A new (hidden) window; `owner` > 0 makes it a window of that one (centred over it). Returns its number.
  result = nextId
  inc nextId
  handlers[result] = handler
  discard pqCreate(cint(result), cint(owner), title.cstring, cint(width), cint(height), cint(minWidth), cint(minHeight))

proc widgetOf*(win: int): pointer = pqWidget(cint(win))   ## QWidget* (parent for the Qt dialogs)
proc showWin*(win: int, maximized = false) = pqShow(cint(win), maximized)
proc invalidate*(win: int) = pqInvalidate(cint(win))
proc repaintNow*(win: int) = pqRepaintNow(cint(win))
proc setTitle*(win: int, title: string) = pqSetTitle(cint(win), title.cstring)
proc setWinEnabled*(win: int, on: bool) = pqSetEnabled(cint(win), on)
proc activate*(win: int) = pqActivate(cint(win))
proc isActive*(win: int): bool = pqIsActive(cint(win))
proc alert*(win: int) = pqAlert(cint(win))
proc closeWin*(win: int) = pqClose(cint(win))
proc destroyWin*(win: int) =
  handlers.del win
  pqDestroy(cint(win))
proc winWidth*(win: int): float32 = pqWidth(cint(win)).float32
proc winHeight*(win: int): float32 = pqHeight(cint(win)).float32
proc setCursorShape*(win: int, shape: int) = pqSetCursor(cint(win), cint(shape))
proc runLoop*() = discard pqExec()
proc quitLoop*() = pqQuit()
proc processEvents*() = pqProcessEvents()
proc ctrlDown*(): bool = pqCtrlDown()
proc setClipboard*(text: string) = pqSetClipboard(text.cstring)
proc clipboardText*(): string =
  let raw = pqClipboardText()
  result = $raw
  cFree(raw)
proc askYesNo*(owner: int, title, text: string): bool = pqAskYesNo(cint(owner), title.cstring, text.cstring)
proc errorBox*(title, text: string) = pqErrorBox(title.cstring, text.cstring)
proc saveGrab*(win: int, path: string): bool = pqSaveGrab(cint(win), path.cstring)

proc popupMenu*(win: int, x, y: float32, entries: openArray[tuple[label: string, cmd: int]]): int =
  ## A context menu at (x, y) of the window; cmd 0 = separator. Returns the chosen command, 0 = dismissed.
  pqMenuBegin()
  for entry in entries:
    if entry.cmd == 0: pqMenuSeparator() else: pqMenuAdd(entry.label.cstring, cint(entry.cmd))
  pqMenuExec(cint(win), x, y).int
