## FeedMatrix (Linux / Wayland) entry point: one Qt widget drawn with QPainter (feedmatrix/gfx.nim) running FeedMatrix's
## platform-neutral code (../../common/src/feedmatrix/app/app.nim), plus what a Wayland desktop offers instead of Win32 habits:
## - one instance over D-Bus: a second `feedmatrix` hands its arguments and xdg-activation token to the first and exits;
## - the window's place: KWin scripting (Wayland clients cannot place themselves), saved on quit, restored on start;
## - the taskbar button shows the unread count and the fetch progress (LauncherEntry);
## - theme "auto" follows the desktop's light / dark mode and accent colour live (xdg-desktop-portal).
## `feedmatrix --import-opml <file>` imports an OPML file (in the running FeedMatrix when there is one) and exits.
## `feedmatrix --autostart` (the login entry) first runs `feedmatrix-sync` (../tools/sync_feedmatrix.py): the Windows FeedMatrix's
## database on the dual-boot partition and this one are made the same; its output goes to sync.log.
##
## Input:  the command line, Qt events (paint, keys, mouse, timers, wake-ups), D-Bus calls of a second start, the portal's
##         settings, the files in ~/.config/feedmatrix.
## Output: the window, kept up to date by the app... procs; the place of the window saved; with --import-opml the feeds in
##         the database.
from std/hashes import hash
from std/monotimes import getMonoTime, ticks
import std/[os, strutils, options, tables, osproc, times, sequtils]
from std/posix import exitnow
import nimqt
import nimqt/[qwidget, qevent, qobject, qapplication, qguiapplication, qcursor, qicon]
import feedcore/appdata
import store/store, opml/opml, fulltext, feedsfile/feedsfile
import ../../common/src/feedmatrix/app/app
import dbus, desktop, kwinbridge
import feedmatrix/[win, gfx, keys]

nimqt.init

const
  glue = currentSourcePath().parentDir / "feedmatrix" / "qtglue.h"
  PlacementDoneTimer = 901    # the KWin placement watcher has done its job: unload it
  AppId = "de.latz.feedmatrix"   # Wayland app id = desktop file name = D-Bus name
  ScreenshotTimer = 902       # tests: $FEEDMATRIX_SCREENSHOT=<file.png> saves the window after a few seconds and quits
  DefaultWidth = 1500
  DefaultHeight = 900
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

proc glueWakeTaken() {.importcpp: "rg::wakeTaken()", header: glue.}
  ## The wake-up event was handled: the next wake posts a new one.
  ## Input:  none
  ## Output: see wakeTaken in qtglue.h
proc glueSetWakeTarget(target: pointer) {.importcpp: "rg::wakeTarget() = (QObject*)#", header: glue.}
  ## Sets the object that gets the wake-up events.
  ## Input:  target: the main widget (QObject*)
  ## Output: none
proc glueWatchFd(fd: cint, onReady: proc () {.cdecl.}) {.importcpp: "rg::watchFd(@)", header: glue.}
  ## Calls a proc whenever there is something to read.
  ## Input:  fd: the file descriptor; onReady: the proc
  ## Output: none
proc glueRequestActivate(widget: pointer) {.importcpp: "rg::requestActivate((QWidget*)#)", header: glue.}
  ## Brings a window to the front.
  ## Input:  widget: the window (QWidget*)
  ## Output: none
proc glueQtPrefersDark(): bool {.importcpp: "rg::qtPrefersDark()", header: glue.}
  ## Qt's own guess at the desktop's mode.
  ## Input:  none
  ## Output: true: dark
proc glueSaveGrab(widget: pointer, path: cstring) {.importcpp: "rg::saveGrab((QWidget*)#, #)", header: glue.}
  ## Saves a picture of the window (tests).
  ## Input:  widget: the window (QWidget*); path: the picture file
  ## Output: the file

# event details, straight from C++ (fewer guesses about nimqt's overloads)
proc keyCode(e: ptr QKeyEvent): cint {.importcpp: "#->key()".}
  ## The key of a key event.
  ## Input:  e: the event
  ## Output: Qt's key code
proc keyText(e: ptr QKeyEvent): cstring {.importcpp: "strdup(#->text().toUtf8().constData())".}
  ## The text a key event types.
  ## Input:  e: the event
  ## Output: UTF-8, the caller frees it with c_free
proc modifierBits(e: ptr QInputEvent): cint {.importcpp: "(int)#->modifiers().toInt()".}
  ## The modifier keys held during an event.
  ## Input:  e: the event
  ## Output: the bits ShiftBit, CtrlBit, AltBit
proc mouseX(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().x()".}
  ## Where the mouse was.
  ## Input:  e: the event
  ## Output: x in the window
proc mouseY(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().y()".}
  ## Where the mouse was.
  ## Input:  e: the event
  ## Output: y in the window
proc mouseButton(e: ptr QMouseEvent): cint {.importcpp: "(int)#->button()".}
  ## The button of a mouse event.
  ## Input:  e: the event
  ## Output: LeftButton, RightButton or another number
proc wheelDelta(e: ptr QWheelEvent): cint {.importcpp: "#->angleDelta().y()".}
  ## How far the wheel was turned.
  ## Input:  e: the event
  ## Output: eighths of a degree, positive = up
proc wheelX(e: ptr QWheelEvent): cdouble {.importcpp: "#->position().x()".}
  ## Where the mouse was when the wheel turned.
  ## Input:  e: the event
  ## Output: x in the window
proc timerIdOf(e: ptr QTimerEvent): cint {.importcpp: "#->timerId()".}
  ## The timer of a timer event.
  ## Input:  e: the event
  ## Output: Qt's timer id
proc eventType(e: ptr QEvent): cint {.importcpp: "(int)#->type()".}
  ## The type of an event.
  ## Input:  e: the event
  ## Output: the number of QEvent::Type
proc isActiveWindow(widget: pointer): bool {.importcpp: "((QWidget*)#)->isActiveWindow()", header: "<QWidget>".}
  ## The window has the keyboard focus.
  ## Input:  widget: the window (QWidget*)
  ## Output: true: it has
proc setCursorShape(widget: pointer, shape: cint) {.importcpp: "((QWidget*)#)->setCursor(QCursor((Qt::CursorShape)#))".}
  ## Sets the mouse pointer over a widget.
  ## Input:  widget: the widget (QWidget*); shape: number of Qt::CursorShape
  ## Output: none
proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}
  ## Frees a string made by strdup.
  ## Input:  p: the string
  ## Output: none

const
  ShiftBit = 0x02000000
  CtrlBit = 0x04000000
  AltBit = 0x08000000
  LeftButton = 1
  RightButton = 2
  ActivationChange = 99       # QEvent::ActivationChange
  ActivationClickNs = 300_000_000   # a press this soon after the window became active is the click that activated it
  QtUser = 1000
  ArrowCursor = 0
  PointingHandCursor = 13
  SizeHorCursor = 6

var
  wheelRest = 0               # high-resolution wheels: eighths of a degree towards the next step
  geometryAnswer: Option[WindowGeometry]
  workDir: string
  cursorShape = -1
  activatedAt = 0'i64         # monotonic ns when the window last became active
  eatingClick = false         # the activating press was swallowed: swallow its release too

proc saveWindowGeometry(geometry: WindowGeometry) =
  ## Keeps the window's place for the next start.
  ## Input:  geometry: place and size
  ## Output: window.txt; errors are ignored
  try: writeFile(workDir / "window.txt", $geometry.x & ":" & $geometry.y & ":" & $geometry.width & ":" & $geometry.height & "\n")
  except CatchableError: discard

proc loadWindowGeometry(): Option[WindowGeometry] =
  ## The window's place at the last exit.
  ## Input:  none (window.txt)
  ## Output: place and size, none = not known
  try: parseGeometry(readFile(workDir / "window.txt").strip())
  except CatchableError: none(WindowGeometry)

proc handleBus()

proc onBusReady() {.cdecl.} =
  ## There is something to read on the D-Bus connection.
  ## Input:  none
  ## Output: see handleBus
  handleBus()

inheritQObject(FeedMatrixWidget, QWidget):
  override paintEvent(e: ptr QPaintEvent):
    # Draws the window.
    # Input:  e: the event
    # Output: the window's content
    gfxPaintBegin(cast[pointer](this))
    appRender()
    gfxPaintEnd()

  override resizeEvent(e: ptr QResizeEvent):
    # The window has another size.
    # Input:  e: the event
    # Output: a repaint request
    invalidate()

  override keyPressEvent(e: ptr QKeyEvent):
    # A key was pressed: passes it on as key and as character.
    # Input:  e: the event
    # Output: appKey, appChar or appFocusPane called
    let code = keyCode(e).int
    let mods = modifierBits(cast[ptr QInputEvent](e)).int
    let ctrl = (mods and CtrlBit) != 0
    let alt = (mods and AltBit) != 0
    if alt:                                     # Alt+1/2/3 focus a pane; other Alt keys belong to the desktop
      if code in '1'.ord .. '3'.ord: appFocusPane(code - '0'.ord)
      return
    if code == 0x01000006 and (mods and ShiftBit) != 0:   # Shift+Insert pastes like Ctrl+V
      appChar(22)
      return
    let raw = keyText(e)
    let text = $raw
    c_free(raw)
    let key = keyOf(code)
    if key != kNone: discard appKey(key, if key == kLetter: char(code) else: '\0')
    let character = typedChar(code, text, ctrl)
    if character >= 0: appChar(character)

  override changeEvent(e: ptr QEvent):
    # The window became active: notes when.
    # Input:  e: the event
    # Output: activatedAt
    if eventType(e) == ActivationChange and isActiveWindow(cast[pointer](this)): activatedAt = getMonoTime().ticks

  override mousePressEvent(e: ptr QMouseEvent):
    # A mouse button went down.
    # Input:  e: the event
    # Output: appClick called, or the click swallowed
    # the click that brings the window back only activates it (Windows: MA_ACTIVATEANDEAT); else it moved the focus
    # to the pane under the mouse
    if activatedAt != 0 and getMonoTime().ticks - activatedAt < ActivationClickNs:
      activatedAt = 0
      eatingClick = true
      return
    activatedAt = 0
    if mouseButton(e) == LeftButton: appClick(mouseX(e).float32, mouseY(e).float32, false)

  override mouseDoubleClickEvent(e: ptr QMouseEvent):
    # A double click.
    # Input:  e: the event
    # Output: appClick called
    if eatingClick: return
    if mouseButton(e) == LeftButton: appClick(mouseX(e).float32, mouseY(e).float32, true)

  override mouseReleaseEvent(e: ptr QMouseEvent):
    # A mouse button was released.
    # Input:  e: the event
    # Output: appMouseUp or appRightClick called
    if eatingClick:
      eatingClick = false
      return
    case mouseButton(e)
    of LeftButton: appMouseUp()
    of RightButton: appRightClick(mouseX(e).float32, mouseY(e).float32)
    else: discard

  override mouseMoveEvent(e: ptr QMouseEvent):
    # The mouse moved.
    # Input:  e: the event
    # Output: appMouseMove called, the pointer's shape
    let (x, y) = (mouseX(e).float32, mouseY(e).float32)
    appMouseMove(x, y)
    let shape = if appOverBorder(x): SizeHorCursor elif appOverTitle(x, y): PointingHandCursor else: ArrowCursor
    if shape != cursorShape:
      cursorShape = shape
      setCursorShape(cast[pointer](this), shape.cint)

  override leaveEvent(e: ptr QEvent):
    # The mouse left the window.
    # Input:  e: the event
    # Output: appMouseLeave called
    appMouseLeave()

  override wheelEvent(e: ptr QWheelEvent):
    # The wheel was turned: whole steps are passed on, the rest is kept.
    # Input:  e: the event
    # Output: appWheel called, wheelRest
    wheelRest += wheelDelta(e).int
    let steps = wheelRest div 120
    wheelRest -= steps * 120
    let ctrl = (modifierBits(cast[ptr QInputEvent](e)) and CtrlBit) != 0
    if steps != 0: appWheel(steps, ctrl, wheelX(e).float32)

  override timerEvent(e: ptr QTimerEvent):
    # A timer fired.
    # Input:  e: the event
    # Output: appTimer called, or the timer's own work done here
    let qtId = timerIdOf(e)
    if qtId notin ourTimers: return
    let id = ourTimers[qtId]
    if id == PlacementDoneTimer:
      killTimer(id)
      unloadScript(placementPlugin())
    elif id == ScreenshotTimer:
      killTimer(id)
      glueSaveGrab(cast[pointer](this), getEnv("FEEDMATRIX_SCREENSHOT").cstring)
      quitApp()
    else: appTimer(id)

  override customEvent(e: ptr QEvent):
    # A thread has news (glueWake).
    # Input:  e: the event
    # Output: a repaint request, appFilesChanged called
    if eventType(e) != QtUser: return
    glueWakeTaken()               # wakes after this one post a new event
    if filesChanged:
      filesChanged = false
      appFilesChanged()
    invalidate()                  # appRender collects what the threads delivered

  override closeEvent(e: ptr QCloseEvent):
    # The window closes: keeps its place and ends the application's work.
    # Input:  e: the event
    # Output: window.txt, appShutdown called
    if busReady() and kwinAvailable() and requestGeometry():
      busWaitFor(1500, proc (): bool =
        handleBus()
        geometryAnswer.isSome)
    # the place from KWin (the frame's corner, as the placement script sets it), the size of the client area (resize()
    # sets that; KWin's frame size includes the decoration)
    var geometry = if geometryAnswer.isSome: geometryAnswer.get
                   else: loadWindowGeometry().get(WindowGeometry(x: -1, y: -1))
    (geometry.width, geometry.height) = (this.width.int, this.height.int)
    saveWindowGeometry(geometry)
    appShutdown()

proc activated(activation: Activation) =
  ## A second `feedmatrix` was started: our window comes forward, its OPML import runs here.
  ## Input:  activation: its arguments and the desktop's activation token
  ## Output: the window in front, the feeds imported
  for path in opmlFiles(activation.args): appImport(path)
  if activation.token.len > 0: putEnv("XDG_ACTIVATION_TOKEN", activation.token)   # Qt's xdg_activation_v1 takes it
  glueRequestActivate(cast[pointer](hwnd))
  if activation.token.len == 0 and kwinAvailable(): activateWindow()            # no token: KWin's own way

proc handleBus() =
  ## Handles what arrived on the D-Bus connection: theme changes, a second start, the window's place from KWin.
  ## Input:  none (the connection)
  ## Output: systemLook, qtDark, geometryAnswer
  busProcess()
  for incoming in busTake():
    if incoming.signal:
      if systemLook.appearanceChanged(incoming):
        qtDark = glueQtPrefersDark()
        appSystemThemeChanged()
    elif incoming.iface == appId:
      case incoming.member
      of "Activate": activated(parseActivation(incoming.strings))
      of "Geometry":
        if incoming.strings.len > 0: geometryAnswer = parseGeometry(incoming.strings[0])
      else: discard

proc say(text: string) =
  ## Writes a line to the console.
  ## Input:  text: the line
  ## Output: stdout
  stdout.writeLine(text)

proc importCommand(database: PDb, path: string) =
  ## `--import-opml <file>`: imports the file without opening the window.
  ## Input:  database: the store; path: the OPML file
  ## Output: feeds and folders in the store, feeds.json, a message; ends the program with code 1 after an error
  try:
    let importResult = database.importOpml(readFile(path))
    writeFileAtomic(appDataFile("feedmatrix", "feeds.json"), database.feedsToJson())   # else the next start would apply the old file
    say("imported " & $importResult.feeds & " feeds, " & $importResult.folders & " new folders, " & $importResult.skipped & " skipped")
  except CatchableError as error:
    say("import failed: " & error.msg)
    quit(1)

proc syncWithWindows() =
  ## Login: the Windows FeedMatrix's database and this one made the same before either is opened (feedmatrix-sync, at most
  ## 120 s; backups only when something changes). Whatever goes wrong (no Windows partition, mounted read-only, another FeedMatrix running) only lands in the log.
  ## Input:  none (feedmatrix-sync in the PATH)
  ## Output: both databases made the same, sync.log
  let tool = findExe("feedmatrix-sync")
  if tool.len == 0: return
  let dir = appDataDir("feedmatrix")
  try:
    createDir(dir)
    # nimqc:ignore(sink/exec-cmd-ex) reason="fixed command, tool path quoted"
    let (output, code) = execCmdEx("timeout 120 " & quoteShell(tool) & " 2>&1")
    writeFile(dir / "sync.log", now().format("yyyy-MM-dd HH:mm:ss") & "  exit " & $code & "\n" & output)
  except CatchableError: discard

proc main() =
  ## Starts the program: single instance, store, settings, window, then the event loop until the window closes.
  ## Input:  none (the command line)
  ## Output: the running program; with --import-opml only the import
  setAppId(AppId)
  var args = commandLineParams()
  if "--autostart" in args:            # the login entry (winsys.setAutostart): sync first, then start as usual
    args = args.filterIt(it != "--autostart")
    syncWithWindows()
  let importing = args.len == 2 and args[0] == "--import-opml"
  # one FeedMatrix: a running one takes over (raises its window, imports the file)
  if busOpen() and not becomeSingle():
    if handOver(args):
      if importing: say("handed to the running FeedMatrix: " & args[1])
      return
    say("another FeedMatrix holds de.latz.feedmatrix but does not answer; starting anyway")
  workDir = appDataDir("feedmatrix")
  createDir(workDir)
  try: setFilePermissions(workDir, {fpUserRead, fpUserWrite, fpUserExec})   # the daemon token is kept in plain text
  except CatchableError: discard
  let database = openStore(workDir / "feedmatrix.db")
  if importing:
    importCommand(database, args[1])
    close(database)
    return
  database.ensureCache()

  let application = newQApplication(args)
  static_QGuiApplication_setDesktopFileName(Q AppId)          # Wayland app id: taskbar entry, KWin rules, icon
  static_QCoreApplication_setApplicationName(Q "FeedMatrix")
  static_QGuiApplication_setWindowIcon(static_QIcon_fromTheme(Q AppId))

  if busReady():
    discard watchAppearance()
    systemLook = readAppearance()
    glueWatchFd(busFd().cint, onBusReady)
  qtDark = glueQtPrefersDark()

  let stateFile = workDir / "feedstate.json"
  appInit(database, workDir, stateFile)
  let widget = newFeedMatrixWidget()
  hwnd = cast[int](widget)
  glueSetWakeTarget(widget)
  widget.setWindowTitle(Q "FeedMatrix")
  widget.setMouseTracking(true)
  widget.setFocusPolicy(Qt_FocusPolicy.StrongFocus)
  widget.setAttribute(WA_OpaquePaintEvent, true)
  widget.setAttribute(WA_KeyCompression, false)
  let (fontName, fontPx) = appFont(1)        # Qt scales logical pixels itself (HiDPI, fractional scaling)
  maxLayouts = 1500
  discard gfxInit(fontName, fontPx)

  let saved = loadWindowGeometry()
  let (width, height) = if saved.isSome and saved.get.width > 200 and saved.get.height > 150: (saved.get.width, saved.get.height)
                        else: (DefaultWidth, DefaultHeight)
  widget.resize(width.cint, height.cint)
  let placing = saved.isSome and saved.get.x >= 0 and busReady() and kwinAvailable()
  if placing: installPlacementWatcher(saved.get.x, saved.get.y)   # before show(): KWin places the window as it maps
  widget.show()
  if placing: setTimer(PlacementDoneTimer, 2000)
  appShown()
  for path in opmlFiles(args): appImport(absolutePath(path))   # `feedmatrix feeds.opml` (opened from the file manager)
  if getEnv("FEEDMATRIX_SCREENSHOT").len > 0: setTimer(ScreenshotTimer, parseInt(getEnv("FEEDMATRIX_SCREENSHOT_MS", "4000")))
  discard application.exec()
  if placing: unloadScript(placementPlugin())
  hwnd = 0
  close(database)
  busClose()
  exitnow(0)   # the loader threads still block in their queues: no C++ teardown under them (Windows ends the same way)

nimqt.insertAllSlotImplementations

when isMainModule:
  main()
