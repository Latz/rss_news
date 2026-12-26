## The platform calls of FeedMatrix's neutral code (../../common/src/feedmatrix) on Qt / Wayland: the twin of
## ../../Windows/src/feedmatrix/win.nim (same names, so the neutral modules import `win` without knowing which).
## The main widget (feedmatrix.nim) registers itself in `hwnd`; Qt work happens on the UI thread, `wake` / `wakeContext`
## may be called from any thread (a posted QEvent::User, coalesced).
##
## Input:  the main widget in `hwnd`; what to do there: a timer, address, text, question, folder to watch.
## Output: the effect on the desktop (repaint, taskbar, browser, clipboard); keys held, clipboard text, answer, window
##         size, theme name; filesChanged when a watched file changed.
from std/hashes import hash
import std/[os, strutils, tables, posix]
import desktop, autotheme

const glue = currentSourcePath().parentDir / "qtglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type Key* = enum   ## the non-character keys the application reacts to
  kNone, kUp, kDown, kPageUp, kPageDown, kHome, kEnd, kEnter, kEsc, kTab, kBackTab, kF1, kF2, kF5, kF9, kF11, kDelete, kLeft, kRight, kSpace, kShiftSpace, kLetter

var
  hwnd*: int                     ## the main widget (QWidget*), 0 before it exists
  systemLook*: Appearance        ## the portal's light / dark and accent (feedmatrix.nim keeps it current)
  qtDark*: bool                  ## Qt's own guess, used when the portal states no preference

proc widgetUpdate(widget: pointer) {.importcpp: "((QWidget*)#)->update()", header: "<QWidget>".}
proc widgetClose(widget: pointer) {.importcpp: "((QWidget*)#)->close()", header: "<QWidget>".}
proc widgetStartTimer(widget: pointer, ms: cint): cint {.importcpp: "((QObject*)#)->startTimer(#)", header: "<QObject>".}
proc widgetKillTimer(widget: pointer, id: cint) {.importcpp: "((QObject*)#)->killTimer(#)", header: "<QObject>".}
proc widgetWidth(widget: pointer): cint {.importcpp: "((QWidget*)#)->width()", header: "<QWidget>".}
proc widgetHeight(widget: pointer): cint {.importcpp: "((QWidget*)#)->height()", header: "<QWidget>".}
proc glueWake() {.importcpp: "rg::wake()", header: glue.}
proc ctrlHeld(): bool {.importcpp: "(QGuiApplication::keyboardModifiers() & Qt::ControlModifier)", header: "<QGuiApplication>".}
proc askQuestion(parent: pointer, title, question: cstring): bool {.importcpp:
  "(QMessageBox::question((QWidget*)#, QString::fromUtf8(#), QString::fromUtf8(#), QMessageBox::Yes | QMessageBox::No, QMessageBox::No) == QMessageBox::Yes)",
  header: "<QMessageBox>".}
proc openUrlQt(url: cstring): bool {.importcpp: "QDesktopServices::openUrl(QUrl(QString::fromUtf8(#)))", header: "<QDesktopServices>".}
proc setClipboardText(text: cstring) {.importcpp: "QGuiApplication::clipboard()->setText(QString::fromUtf8(#))", header: "<QClipboard>".}
proc clipboardText(): cstring {.importcpp: "strdup(QGuiApplication::clipboard()->text().toUtf8().constData())", header: "<QClipboard>".}

proc invalidate*() =
  if hwnd != 0: widgetUpdate(cast[pointer](hwnd))

proc titleBar*(dark: bool, rgb: uint32) =
  discard dark; discard rgb   ## KWin draws the decoration in the desktop's colours

proc wake*(target: int, message: uint32) {.nimcall, gcsafe.} =
  discard target; discard message
  glueWake()   ## feedlink thread
proc wakeContext*(context: int) {.nimcall, gcsafe.} =
  discard context
  glueWake()            ## refresh, seeker, loader threads

# ---------------------------------------------------------------- timers (QObject::startTimer on the main widget)
var
  qtTimers: Table[int, cint]     # our id -> Qt's id
  ourTimers*: Table[cint, int]   # Qt's id -> our id (feedmatrix.nim's timerEvent)

proc killTimer*(id: int) =
  if id in qtTimers:
    if hwnd != 0: widgetKillTimer(cast[pointer](hwnd), qtTimers[id])
    ourTimers.del qtTimers[id]
    qtTimers.del id

proc setTimer*(id, milliseconds: int) =
  killTimer(id)
  if hwnd == 0: return
  let qtId = widgetStartTimer(cast[pointer](hwnd), cint(max(1, milliseconds)))
  if qtId > 0:
    qtTimers[id] = qtId
    ourTimers[qtId] = id

proc quitApp*() =
  if hwnd != 0: widgetClose(cast[pointer](hwnd))

# ---------------------------------------------------------------- the taskbar entry
proc unreadChanged*(count: int) =
  discard count   ## no unread badge on the taskbar button (as on Windows)

proc fetchProgress*(fraction: float) =
  ## The own fetching's progress as a bar on the taskbar button (< 0: none).
  setLauncher(0, fraction)

proc nextIconFrame*() = discard   ## Windows turns its icon's colours while fetching; here the taskbar shows progress
proc resetIcon*() = fetchProgress(-1)

proc systemTheme*(): string =
  ## The palette of theme "auto": the desktop's light / dark mode and accent colour (xdg-desktop-portal).
  themeFor(systemLook, qtDark)

# ---------------------------------------------------------------- small things
proc ctrlDown*(): bool = ctrlHeld()

proc askYesNo*(question: string): bool =
  askQuestion(cast[pointer](hwnd), "FeedMatrix", question.cstring)

proc openUrl*(url: string) =
  ## Through the portal's OpenURI when sandboxed, else the desktop's default browser (KIO / xdg-open).
  if url.startsWith("http://") or url.startsWith("https://"): discard openUrlQt(url.cstring)

proc openFile*(path: string) =
  discard openUrlQt(("file://" & path).cstring)

proc toClipboard*(text: string) = setClipboardText(text.cstring)

proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}

proc fromClipboard*(): string =
  let text = clipboardText()
  result = $text
  c_free(text)

proc clientSize*(): (float32, float32) =
  if hwnd == 0: (1500'f32, 900'f32)
  else: (widgetWidth(cast[pointer](hwnd)).float32, widgetHeight(cast[pointer](hwnd)).float32)

# ---------------------------------------------------------------- watching settings.json / feeds.json (inotify)
type WatchArgs = object
  dir: string
  names: seq[string]

var
  watcher: Thread[WatchArgs]
  filesChanged*: bool            ## set by the watcher thread, taken by feedmatrix.nim on the next wake

proc inotify_init1(flags: cint): cint {.importc, header: "<sys/inotify.h>".}
proc inotify_add_watch(fd: cint, path: cstring, mask: uint32): cint {.importc, header: "<sys/inotify.h>".}
var
  IN_CLOSE_WRITE {.importc, header: "<sys/inotify.h>".}: uint32
  IN_MOVED_TO {.importc, header: "<sys/inotify.h>".}: uint32
  IN_CREATE {.importc, header: "<sys/inotify.h>".}: uint32

proc watchMain(args: WatchArgs) {.thread.} =
  ## Blocks in read(); an event naming one of the files sets filesChanged and wakes the UI thread.
  let fd = inotify_init1(0)
  if fd < 0: return
  if inotify_add_watch(fd, args.dir.cstring, IN_CLOSE_WRITE or IN_MOVED_TO or IN_CREATE) < 0: return
  var buffer: array[8192, byte]
  while true:
    let got = read(fd, addr buffer[0], buffer.len)
    if got <= 0: break
    var offset = 0
    var hit = false
    while offset + 16 <= got:   # struct inotify_event: wd, mask, cookie, len, name[len]
      let nameLen = int(cast[ptr uint32](addr buffer[offset + 12])[])
      var name = ""
      for i in 0 ..< nameLen:
        let c = char(buffer[offset + 16 + i])
        if c == '\0': break
        name.add c
      if name in args.names: hit = true
      offset += 16 + nameLen
    if hit:
      {.cast(gcsafe).}: filesChanged = true
      glueWake()

proc watchFiles*(dir: string, names: seq[string]) =
  ## Starts the watcher (once) for the files `names` directly in `dir`.
  createThread(watcher, watchMain, WatchArgs(dir: dir, names: names))

