## The platform calls of FeedMatrix's neutral code (../../common/src/feedmatrix) on Qt / Wayland: the twin of
## ../../Windows/src/feedmatrix/win.nim (same names, so the neutral modules import `win` without knowing which).
## The main widget (feedmatrix.nim) registers itself in `hwnd`; Qt work happens on the UI thread, `wake` / `wakeContext`
## may be called from any thread (a posted QEvent::User, coalesced).
##
## Input:  the main widget in `hwnd`; what to do there: a timer, address, text, folder to watch.
## Output: the effect on the desktop (repaint, taskbar, browser, clipboard); keys held, clipboard text, answer, window
##         size, theme name; filesChanged when a watched file changed.
from std/hashes import hash
import std/[os, osproc, strutils, tables, posix]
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
  ## Asks for a repaint.
  ## Input:  widget: the widget (QWidget*)
  ## Output: none
proc widgetClose(widget: pointer) {.importcpp: "((QWidget*)#)->close()", header: "<QWidget>".}
  ## Closes a window.
  ## Input:  widget: the window (QWidget*)
  ## Output: none
proc widgetStartTimer(widget: pointer, ms: cint): cint {.importcpp: "((QObject*)#)->startTimer(#)", header: "<QObject>".}
  ## Starts a timer.
  ## Input:  widget: who gets its events (QObject*); ms: the interval
  ## Output: Qt's timer id, 0 = failed
proc widgetKillTimer(widget: pointer, id: cint) {.importcpp: "((QObject*)#)->killTimer(#)", header: "<QObject>".}
  ## Stops a timer.
  ## Input:  widget: whose it is (QObject*); id: Qt's timer id
  ## Output: none
proc widgetWidth(widget: pointer): cint {.importcpp: "((QWidget*)#)->width()", header: "<QWidget>".}
  ## The width of a widget.
  ## Input:  widget: the widget (QWidget*)
  ## Output: logical pixels
proc widgetHeight(widget: pointer): cint {.importcpp: "((QWidget*)#)->height()", header: "<QWidget>".}
  ## The height of a widget.
  ## Input:  widget: the widget (QWidget*)
  ## Output: logical pixels
proc glueWake() {.importcpp: "rg::wake()", header: glue.}
  ## Wakes the UI thread; from any thread.
  ## Input:  none
  ## Output: see wake in qtglue.h
proc ctrlHeld(): bool {.importcpp: "(QGuiApplication::keyboardModifiers() & Qt::ControlModifier)", header: "<QGuiApplication>".}
  ## The Ctrl key is held down.
  ## Input:  none
  ## Output: true: it is
proc openUrlQt(url: cstring): bool {.importcpp: "QDesktopServices::openUrl(QUrl(QString::fromUtf8(#)))", header: "<QDesktopServices>".}
  ## Opens an address with the desktop's program for it.
  ## Input:  url: the address as UTF-8
  ## Output: true: the desktop took it
proc setClipboardText(text: cstring) {.importcpp: "QGuiApplication::clipboard()->setText(QString::fromUtf8(#))", header: "<QClipboard>".}
  ## Puts a text into the clipboard.
  ## Input:  text: the text as UTF-8
  ## Output: the clipboard
proc clipboardText(): cstring {.importcpp: "strdup(QGuiApplication::clipboard()->text().toUtf8().constData())", header: "<QClipboard>".}
  ## The clipboard's text.
  ## Input:  none
  ## Output: UTF-8, the caller frees it with c_free

proc invalidate*() =
  ## Asks for a repaint of the main window.
  ## Input:  none (hwnd)
  ## Output: a paintEvent follows
  if hwnd != 0: widgetUpdate(cast[pointer](hwnd))

proc titleBar*(dark: bool, rgb: uint32) =
  ## Nothing to do on Linux.
  ## Input:  dark, rgb: not used
  ## Output: none
  discard dark; discard rgb   ## KWin draws the decoration in the desktop's colours

proc wake*(target: int, message: uint32) {.nimcall, gcsafe.} =
  ## Called by the feedlink thread when it has news: the window repaints and collects them.
  ## Input:  target, message: not used
  ## Output: a customEvent follows
  discard target; discard message
  glueWake()   ## feedlink thread
proc wakeContext*(context: int) {.nimcall, gcsafe.} =
  ## The same for the refresh, seeker and loader threads.
  ## Input:  context: not used
  ## Output: a customEvent follows
  discard context
  glueWake()            ## refresh, seeker, loader threads

# ---------------------------------------------------------------- timers (QObject::startTimer on the main widget)
var
  qtTimers: Table[int, cint]     # our id -> Qt's id
  ourTimers*: Table[cint, int]   # Qt's id -> our id (feedmatrix.nim's timerEvent)

proc killTimer*(id: int) =
  ## Stops a timer of the main window.
  ## Input:  id: the timer's number
  ## Output: qtTimers, ourTimers
  if id in qtTimers:
    if hwnd != 0: widgetKillTimer(cast[pointer](hwnd), qtTimers[id])
    ourTimers.del qtTimers[id]
    qtTimers.del id

proc setTimer*(id, milliseconds: int) =
  ## Starts a timer of the main window, or sets a running one anew.
  ## Input:  id: the timer's number; milliseconds: its interval
  ## Output: appTimer is called with `id` until killTimer; nothing before the window exists
  killTimer(id)
  if hwnd == 0: return
  let qtId = widgetStartTimer(cast[pointer](hwnd), cint(max(1, milliseconds)))
  if qtId > 0:
    qtTimers[id] = qtId
    ourTimers[qtId] = id

proc quitApp*() =
  ## Ends the program by closing the main window.
  ## Input:  none (hwnd)
  ## Output: a closeEvent follows
  if hwnd != 0: widgetClose(cast[pointer](hwnd))

# ---------------------------------------------------------------- the taskbar entry
proc unreadChanged*(count: int) =
  ## The number of unread stories changed.
  ## Input:  count: the number
  ## Output: none
  discard count   ## no unread badge on the taskbar button (as on Windows)

proc fetchProgress*(fraction: float) =
  ## The own fetching's progress as a bar on the taskbar button (< 0: none).
  ## Input:  fraction: 0 to 1, below 0 = finished
  ## Output: the taskbar entry
  setLauncher(0, fraction)

proc nextIconFrame*() =
  ## Nothing to do on Linux.
  ## Input:  none
  ## Output: none
  discard
proc resetIcon*() =
  ## Takes the progress bar off the taskbar button.
  ## Input:  none
  ## Output: the taskbar entry
  fetchProgress(-1)

proc systemTheme*(): string =
  ## The palette of theme "auto": the desktop's light / dark mode and accent colour (xdg-desktop-portal).
  ## Input:  none (systemLook, qtDark)
  ## Output: the theme's name
  themeFor(systemLook, qtDark)

proc showAlert*(title, text: string) =
  ## A desktop notification, through notify-send (libnotify); none when that is not installed.
  ## Input:  title: its heading; text: what is below (plain, its & and < are escaped: the body may hold markup)
  ## Output: the notification
  # nimqc:ignore(sink/exec-cmd) reason="title and text quoted"
  discard execCmd("notify-send -a FeedMatrix -i de.latz.feedmatrix -- " & quoteShell(title) & " " &
                  quoteShell(text.multiReplace(("&", "&amp;"), ("<", "&lt;"))) & " &")   # &: the UI does not wait for it

# ---------------------------------------------------------------- small things
proc ctrlDown*(): bool =
  ## The Ctrl key is held down.
  ## Input:  none
  ## Output: true: it is
  ctrlHeld()

proc openUrl*(url: string) =
  ## Through the portal's OpenURI when sandboxed, else the desktop's default browser (KIO / xdg-open).
  ## Input:  url: the address; anything but http(s) is ignored
  ## Output: the browser
  if url.startsWith("http://") or url.startsWith("https://"): discard openUrlQt(url.cstring)

proc openFile*(path: string) =
  ## Opens a file with the desktop's program for it.
  ## Input:  path: the file's absolute path
  ## Output: the program
  discard openUrlQt(("file://" & path).cstring)

proc toClipboard*(text: string) =
  ## Puts a text into the clipboard.
  ## Input:  text: the text as UTF-8
  ## Output: the clipboard
  setClipboardText(text.cstring)

proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}
  ## Frees a string made by strdup.
  ## Input:  p: the string
  ## Output: none

proc fromClipboard*(): string =
  ## The clipboard's text.
  ## Input:  none
  ## Output: the text as UTF-8, "" when it holds none
  let text = clipboardText()
  result = $text
  c_free(text)

proc clientSize*(): (float32, float32) =
  ## The size of the main window's content.
  ## Input:  none (hwnd)
  ## Output: width and height in logical pixels, 1500 x 900 before the window exists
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
  ## Linux: a new inotify instance.
  ## Input:  flags: 0 = blocking
  ## Output: its file descriptor, below 0 = failed
proc inotify_add_watch(fd: cint, path: cstring, mask: uint32): cint {.importc, header: "<sys/inotify.h>".}
  ## Linux: watches a file or folder.
  ## Input:  fd: the inotify instance; path: what to watch; mask: which events
  ## Output: a watch number, below 0 = failed
var
  IN_CLOSE_WRITE {.importc, header: "<sys/inotify.h>".}: uint32
  IN_MOVED_TO {.importc, header: "<sys/inotify.h>".}: uint32
  IN_CREATE {.importc, header: "<sys/inotify.h>".}: uint32

proc watchMain(args: WatchArgs) {.thread.} =
  ## Blocks in read(); an event naming one of the files sets filesChanged and wakes the UI thread.
  ## Input:  args: folder and file names
  ## Output: filesChanged, a customEvent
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
  ## Input:  dir: the folder; names: the files' names
  ## Output: the thread running
  createThread(watcher, watchMain, WatchArgs(dir: dir, names: names))

