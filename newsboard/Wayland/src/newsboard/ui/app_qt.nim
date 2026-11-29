## The Newsboard window on Wayland: a frameless, translucent Qt widget (nimqt) with KWin's blur behind it -- the glass of
## the Windows version. What the window shows and how it reacts is the shared board view (common/ui/boardview.nim)
## drawn on a QPainter canvas; this file is the window, its timers, the pointer plumbing (hover, click, long-press and
## edge dragging through the compositor), Ctrl + wheel opacity, the context menu, the tray and the desktop around it:
## - position and "always on top" through KWin scripts (a Wayland client can neither place nor raise itself); KWin
##   reports the place after every move / resize, like WM_EXITSIZEMOVE on Windows;
## - one instance on the session bus (de.latz.newsboard): a second start raises this window (xdg-activation);
## - the automatic colour scheme follows the portal's light / dark and accent colour, live.

from std/hashes import hash
import std/[os, strutils, tables, options]
from std/posix import exitnow
import nimqt
import nimqt/[qwidget, qevent, qobject, qapplication, qguiapplication, qicon]
import dbus, desktop, kwinbridge
import qtwidgets
import ./canvas_qt
import config, model, i18n, platform
import ui/boardview
export boardview

nimqt.init

const
  glue = currentSourcePath().parentDir.parentDir / "nbglue.h"
  AppId* = "de.latz.newsboard"
  HoldMs = 500      # a press held this long (without moving) turns into a window drag
  HoldSlop = 4.0    # pixels the pointer may wander during that time
  PlacementDoneMs = 2000
  KeepAboveDelayMs = 400   # KWin knows the window only once it is mapped
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue) & staticRead(glue.parentDir.parentDir.parentDir.parentDir.parentDir / "common/Linux/qtwayland/src/qtkit.h")) & " */".}   # a changed header changes this file: Nim recompiles it

{.push header: glue.}
proc nbInitEvents(handler: proc (n: cint) {.cdecl.}) {.importcpp: "qk::initEvents(@)".}
proc nbPostEvent(n: cint) {.importcpp: "qk::postEvent(@)".}
proc nbWatchFd(fd: cint, onReady: proc () {.cdecl.}) {.importcpp: "qk::watchFd(@)".}
proc nbQtPrefersDark(): bool {.importcpp: "qk::qtPrefersDark()".}
proc nbSetBlur(widget: pointer, enable: bool, radius: cfloat) {.importcpp: "qk::setBlur((QWidget*)#, #, #)".}
proc nbStartMove(widget: pointer) {.importcpp: "qk::startMove((QWidget*)#)".}
proc nbStartResize(widget: pointer, edges: cint) {.importcpp: "qk::startResize((QWidget*)#, #)".}
proc nbRequestActivate(widget: pointer) {.importcpp: "qk::requestActivate((QWidget*)#)".}
proc nbMenuBegin(parent: pointer) {.importcpp: "qk::menuBegin((QWidget*)#)".}
proc nbMenuAdd(label: cstring, checked: bool, action: cint) {.importcpp: "qk::menuAdd(@)".}
proc nbMenuSeparator() {.importcpp: "qk::menuSeparator()".}
proc nbMenuPopup(parent: pointer, x, y: cfloat) {.importcpp: "qk::menuPopup((QWidget*)#, #, #)".}
proc nbTrayAvailable(): bool {.importcpp: "qk::trayAvailable()".}
proc nbTrayShow(icon, tooltip, openLabel, quitLabel: cstring, onOpen, onQuit: cint) {.importcpp: "qk::trayShow(@)".}
proc nbTrayHide() {.importcpp: "qk::trayHide()".}
proc nbSaveGrab(widget: pointer, path: cstring) {.importcpp: "qk::saveGrab((QWidget*)#, #)".}
{.pop.}

# event details, straight from C++
proc mouseX(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().x()".}
proc mouseY(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().y()".}
proc mouseButton(e: ptr QMouseEvent): cint {.importcpp: "(int)#->button()".}
proc wheelDelta(e: ptr QWheelEvent): cint {.importcpp: "#->angleDelta().y()".}
proc ctrlHeld(e: ptr QWheelEvent): bool {.importcpp: "(#->modifiers() & Qt::ControlModifier)".}
proc timerIdOf(e: ptr QTimerEvent): cint {.importcpp: "#->timerId()".}
proc ignoreEvent(e: ptr QCloseEvent) {.importcpp: "#->ignore()".}
proc setCursorShape(widget: pointer, shape: cint) {.importcpp: "((QWidget*)#)->setCursor(QCursor((Qt::CursorShape)#))", header: "<QCursor>".}
proc widgetUpdate(widget: pointer) {.importcpp: "((QWidget*)#)->update()", header: "<QWidget>".}
proc widgetRepaint(widget: pointer) {.importcpp: "((QWidget*)#)->repaint()", header: "<QWidget>".}
proc widgetStartTimer(widget: pointer, ms: cint): cint {.importcpp: "((QObject*)#)->startTimer(#)", header: "<QObject>".}
proc widgetKillTimer(widget: pointer, id: cint) {.importcpp: "((QObject*)#)->killTimer(#)", header: "<QObject>".}
proc processEvents() {.importcpp: "QCoreApplication::processEvents()", header: "<QCoreApplication>".}
proc quitApplication() {.importcpp: "QCoreApplication::quit()", header: "<QCoreApplication>".}
proc openUrlQt(url: cstring): bool {.importcpp: "QDesktopServices::openUrl(QUrl(QString::fromUtf8(#)))", header: "<QDesktopServices>".}

const
  LeftButton = 1
  RightButton = 2
  ArrowCursor = 0
  PointingHandCursor = 13
  SizeVerCursor = 5
  SizeHorCursor = 6
  SizeBDiagCursor = 7   # ↗↙
  SizeFDiagCursor = 8   # ↖↘
  EdgeTop = 1
  EdgeLeft = 2
  EdgeRight = 4
  EdgeBottom = 8

type TimerKind = enum tkTick, tkSkeleton, tkTip, tkHold, tkFade, tkRowAnim, tkPlacementDone, tkKeepAbove, tkScreenshot

var
  widgetHandle: pointer        # the main widget (QWidget*)
  canvas: QtCanvas
  themeGen = -1
  pressing: bool
  pressX, pressY: float
  wheelRest: int
  cursorShape = -1
  timers: array[TimerKind, cint]   # Qt's timer ids, 0 = not running
  quitting: bool
  closing: bool                    # the board is being closed: KWin's answers save nothing any more
  askingKwin: bool                 # windowRect waits for KWin's answer: it saves nothing either
  geometryAnswers: int             # KWin's Geometry calls so far
  inTray: bool
  kwin: bool                       # KWin scripting answers
  placing: bool
  geometry: WindowGeometry         # the window's place as KWin last reported it (size: the widget's)
  geometryKnown: bool
  systemLook: Appearance           # the portal's light / dark and accent colour
  application: ptr QApplication

template gApp*: untyped = gBoard   ## the board state the controller talks to

proc windowWidget*(): Widget = widgetHandle

# ---------------------------------------------------------------- timers
proc startTimer(kind: TimerKind, ms: int) =
  if widgetHandle == nil or timers[kind] != 0: return
  timers[kind] = widgetStartTimer(widgetHandle, cint(ms))

proc stopTimer(kind: TimerKind) =
  if widgetHandle != nil and timers[kind] != 0: widgetKillTimer(widgetHandle, timers[kind])
  timers[kind] = 0

proc requestDraw() =
  if widgetHandle != nil: widgetUpdate(widgetHandle)

proc pumpFrame*() =
  ## Draws one frame right now. The start-up code calls it between its blocking load steps so the
  ## placeholder animation keeps moving although the event loop is not running yet.
  if widgetHandle != nil: widgetRepaint(widgetHandle)
  processEvents()

var handleBusProc: proc ()   # handleBus, defined further down (windowRect waits for KWin's answer with it)

# ---------------------------------------------------------------- the place on the desktop (KWin)
proc windowRect*(): tuple[x, y, w, h: int] =
  ## The place KWin last reported (after a move / resize, or the one the window was put at) and the current size.
  if widgetHandle == nil: return (0, 0, 0, 0)
  if kwin and not askingKwin and requestGeometry():   # the last word on the place (also after moves no watcher saw)
    askingKwin = true
    let before = geometryAnswers
    busWaitFor(1000, proc (): bool =
      handleBusProc()
      geometryAnswers != before)
    askingKwin = false
  let widget = cast[ptr QWidget](widgetHandle)
  let x = if geometryKnown: geometry.x else: -32001   # unknown (no KWin): the controller keeps the saved place
  (x, geometry.y, widget.width.int, widget.height.int)

proc setAlwaysOnTop*(enabled: bool) =
  ## KWin's keepAbove: Qt's WindowStaysOnTopHint does nothing for a Wayland client.
  gBoard.alwaysOnTop = enabled
  if kwin: setKeepAbove(enabled)

proc openUrl*(url: string) =
  ## The desktop's browser (KIO / the portal's OpenURI).
  if url.len > 0: discard openUrlQt(url.cstring)

proc openPath*(path: string) =
  discard openUrlQt(("file://" & path).cstring)

proc quitLoop*() =
  quitting = true
  nbTrayHide()
  if widgetHandle != nil: discard cast[ptr QWidget](widgetHandle).close()
  quitApplication()

proc runLoop*() =
  discard application.exec()
  if kwin:
    unloadScript(watcherPlugin())
    if placing: unloadScript(placementPlugin())
  busClose()
  widgetHandle = nil

proc showFromTray() =
  if not inTray: return
  inTray = false
  nbTrayHide()
  nbRequestActivate(widgetHandle)
  if kwin and gBoard.alwaysOnTop: startTimer(tkKeepAbove, KeepAboveDelayMs)   # a remapped window is a new one to KWin

proc toTray() =
  ## The tray button: the window goes, an icon in the system tray (StatusNotifierItem) brings it back.
  if not nbTrayAvailable(): return
  inTray = true
  nbTrayShow(AppId, "Newsboard", tr("Open").cstring, tr("Quit").cstring,
             registerAction(showFromTray), registerAction(proc () =
               closing = true
               if not gBoard.onQuit.isNil: gBoard.onQuit() else: quitLoop()))
  cast[ptr QWidget](widgetHandle).hide()

# ---------------------------------------------------------------- D-Bus: one instance, KWin's answers, the portal
proc handleBus() =
  busProcess()
  for incoming in busTake():
    if incoming.signal:
      if systemLook.appearanceChanged(incoming):
        refreshPalette(gBoard)
        requestDraw()
    elif incoming.iface == appId:
      case incoming.member
      of "Activate":   # a second start: this window comes forward
        let activation = parseActivation(incoming.strings)
        if inTray: showFromTray()
        if activation.token.len > 0: putEnv("XDG_ACTIVATION_TOKEN", activation.token)
        nbRequestActivate(widgetHandle)
        if activation.token.len == 0 and kwin: activateWindow()
      of "Geometry":   # KWin: after a move / resize (watcher) or on request
        if incoming.strings.len > 0:
          let answer = parseGeometry(incoming.strings[0])
          if answer.isSome:
            geometry = answer.get
            geometryKnown = true
            inc geometryAnswers
            if not closing and not askingKwin and not gBoard.onGeom.isNil: gBoard.onGeom()   # the controller saves the place (windowRect)
      else: discard

proc onBusReady() {.cdecl.} = handleBus()
handleBusProc = handleBus

proc systemDark(): bool {.nimcall, gcsafe.} =
  {.cast(gcsafe).}: systemLook.prefersDark(nbQtPrefersDark())

proc systemAccentColour(): int {.nimcall, gcsafe.} =
  {.cast(gcsafe).}: systemLook.accent.accentRgb

proc postToLoop(target: int, msg: uint32) {.nimcall, gcsafe.} =
  ## Any thread: queue the event for the UI thread (one QEvent per message, none is merged).
  discard target
  nbPostEvent(cint(msg))

proc onUiEvent(n: cint) {.cdecl.} =
  if n in 1 .. ord(high(UiEvent)): discard handleUiEvent(gBoard, UiEvent(n))

proc installLoopHooks*() =
  ## Before anything else runs: one instance (a second start hands over and exits), Qt, the hooks of the shared code.
  setAppId(AppId)
  if busOpen() and not becomeSingle():
    if handOver(commandLineParams()): quit(0)
  application = newQApplication(commandLineParams())
  static_QGuiApplication_setDesktopFileName(Q AppId)    # Wayland app id: taskbar entry, KWin rules, icon
  static_QCoreApplication_setApplicationName(Q "newsboard")
  static_QGuiApplication_setApplicationDisplayName(Q "Newsboard")
  static_QGuiApplication_setWindowIcon(static_QIcon_fromTheme(Q AppId))
  initWidgetKit()
  initFonts()
  nbInitEvents(onUiEvent)
  if busReady():
    discard watchAppearance()
    systemLook = readAppearance()
    nbWatchFd(busFd().cint, onBusReady)
    kwin = kwinAvailable()
  wakeHook = postToLoop
  darkHook = systemDark
  accentHook = systemAccentColour

# ---------------------------------------------------------------- the window
proc edgesAt(x, y: float): int =
  ## The window edges under the point (resize border), 0 = none.
  let w = gBoard.width.float
  let h = gBoard.height.float
  let border = ResizeBorder.float
  if x < border: result = result or EdgeLeft
  if x >= w - border: result = result or EdgeRight
  if y < border: result = result or EdgeTop
  if y >= h - border: result = result or EdgeBottom

proc cursorFor(edges: int): int =
  case edges
  of EdgeLeft, EdgeRight: SizeHorCursor
  of EdgeTop, EdgeBottom: SizeVerCursor
  of EdgeTop or EdgeLeft, EdgeBottom or EdgeRight: SizeFDiagCursor
  of EdgeTop or EdgeRight, EdgeBottom or EdgeLeft: SizeBDiagCursor
  else: ArrowCursor

proc beginMove() =
  pressing = false
  gBoard.tipVisible = false
  stopTimer(tkHold)
  nbStartMove(widgetHandle)

proc showMenu(x, y: float, target: int) =
  nbMenuBegin(widgetHandle)
  for entry in gBoard.menuEntries(target):
    if entry.separator: nbMenuSeparator()
    else:
      let command = entry.command
      nbMenuAdd(entry.label.cstring, entry.checked, registerAction(proc () = runMenuCommand(gBoard, command, target)))
  nbMenuPopup(widgetHandle, x, y)

inheritQObject(BoardWidget, QWidget):
  override paintEvent(e: ptr QPaintEvent):
    if themeGen != gBoard.themeGen:
      canvas.colors = brushSpecs(gBoard.palette)
      themeGen = gBoard.themeGen
    beginFrame(cast[pointer](this))
    canvas.clipWindow(gBoard.width.float32, gBoard.height.float32, WindowRadius)
    drawFrame(canvas, gBoard)
    endFrame()

  override resizeEvent(e: ptr QResizeEvent):
    onSize(gBoard, this.width.int32, this.height.int32)
    nbSetBlur(cast[pointer](this), true, WindowRadius)   # the blur follows the rounded shape

  override mousePressEvent(e: ptr QMouseEvent):
    let (x, y) = (mouseX(e).float, mouseY(e).float)
    if mouseButton(e) != LeftButton: return
    pressX = x
    pressY = y
    let edges = edgesAt(x, y)
    if edges != 0:
      nbStartResize(cast[pointer](this), edges.cint)
      return
    if gBoard.isDragZone(x.float32, y.float32):   # empty tab-bar space and the status bar drag the window
      beginMove()
      return
    pressing = true
    stopTimer(tkHold)
    startTimer(tkHold, HoldMs)

  override mouseReleaseEvent(e: ptr QMouseEvent):
    let (x, y) = (mouseX(e).float32, mouseY(e).float32)
    gBoard.tipVisible = false
    stopTimer(tkHold)
    case mouseButton(e)
    of RightButton:
      showMenu(x, y, gBoard.articleAt(x, y))
      requestRender()
    of LeftButton:
      if pressing:
        pressing = false
        clickAt(gBoard, x, y)
    else: discard

  override mouseMoveEvent(e: ptr QMouseEvent):
    let (x, y) = (mouseX(e).float, mouseY(e).float)
    if pressing and (abs(x - pressX) > HoldSlop or abs(y - pressY) > HoldSlop):
      stopTimer(tkHold)   # moved too soon: an ordinary click or a scroll gesture, not a long press
    updateHover(gBoard, x.float32, y.float32)
    let edges = edgesAt(x, y)
    let shape = if edges != 0: cursorFor(edges) elif gBoard.isHot(): PointingHandCursor else: ArrowCursor
    if shape != cursorShape:
      cursorShape = shape
      setCursorShape(cast[pointer](this), shape.cint)

  override leaveEvent(e: ptr QEvent):
    updateHover(gBoard, -1, -1)

  override wheelEvent(e: ptr QWheelEvent):
    if not ctrlHeld(e): return
    wheelRest += wheelDelta(e).int                 # Ctrl + wheel: window opacity (precision wheels send small steps)
    let notches = wheelRest div 120
    wheelRest -= notches * 120
    if notches != 0: stepOpacity(gBoard, notches)

  override timerEvent(e: ptr QTimerEvent):
    let id = timerIdOf(e)
    var kind = tkTick
    var found = false
    for k in TimerKind:
      if timers[k] == id and id != 0: (kind, found) = (k, true)
    if not found: return
    case kind
    of tkTick:
      if not gBoard.onTick.isNil: gBoard.onTick()
      requestRender()   # relative timestamps age
    of tkSkeleton:
      if gBoard.loaded: stopTimer(tkSkeleton) else: requestRender()
    of tkTip:
      stopTimer(tkTip)
      showTip(gBoard)
    of tkHold:
      stopTimer(tkHold)
      if pressing: beginMove()   # the button stayed down: switch to moving the window
      requestRender()
    of tkFade:
      requestRender()
      if gBoard.fadeAlpha() >= 1: stopTimer(tkFade)
    of tkRowAnim:
      requestRender()
      if gBoard.rowAnimProgress() >= 1: stopTimer(tkRowAnim)
    of tkPlacementDone:
      stopTimer(tkPlacementDone)
      unloadScript(placementPlugin())
      placing = false
    of tkKeepAbove:
      stopTimer(tkKeepAbove)
      setKeepAbove(gBoard.alwaysOnTop)
    of tkScreenshot:   # tests: $NEWSBOARD_SCREENSHOT=<file.png> saves the window after a while and quits
      stopTimer(tkScreenshot)
      nbSaveGrab(cast[pointer](this), getEnv("NEWSBOARD_SCREENSHOT").cstring)
      closing = true
      if not gBoard.onQuit.isNil: gBoard.onQuit() else: quitLoop()

  override closeEvent(e: ptr QCloseEvent):
    if quitting: return
    ignoreEvent(e)   # the controller saves first, then quitLoop closes for real
    closing = true
    if not gBoard.onQuit.isNil: gBoard.onQuit() else: quitLoop()

proc createMainWindow*(x, y, width, height: int, onTop: bool, opacityPct: int) =
  initBoard(gBoard, width.int32, height.int32, onTop, opacityPct)
  gBoard.noAlwaysOnTop = not kwin   # without KWin a Wayland client cannot stay on top
  gBoard.wakeTarget = 1
  gBoard.imageMsg = uint32(ord(ueImageDone))
  gBoard.invalidate = requestDraw
  gBoard.setTipTimer = proc (start: bool) =
    stopTimer(tkTip)
    if start: startTimer(tkTip, TipDelayMs)
  gBoard.stopSkeleton = proc () = stopTimer(tkSkeleton)
  gBoard.startFade = proc () = startTimer(tkFade, TabFadeFrameMs)
  gBoard.startRowAnim = proc () = startTimer(tkRowAnim, TabFadeFrameMs)
  gBoard.openUrl = openUrl
  gBoard.decodeImage = decodeImageFile
  if nbTrayAvailable(): gBoard.onTray = toTray

  setOpaque(false)
  let widget = newBoardWidget()
  widgetHandle = cast[pointer](widget)
  widget.setWindowTitle(Q "Newsboard")
  widget.setWindowFlag(FramelessWindowHint, true)
  widget.setAttribute(WA_TranslucentBackground, true)
  widget.setMouseTracking(true)
  widget.setMinimumSize(MinWindowWidth.cint, MinWindowHeight.cint)
  widget.resize(width.cint, height.cint)
  geometry = WindowGeometry(x: x, y: y, width: width, height: height)
  if kwin:
    if x > -30000 and y > -30000:
      placing = installPlacementWatcher(x, y)   # before show(): KWin places the window as it maps it
      geometryKnown = placing
    installGeometryWatcher()                    # KWin reports the place after every move / resize
  gBoard.ready = true
  startTimer(tkTick, TickMs)
  startTimer(tkSkeleton, SkeletonMs)
  widget.show()
  nbSetBlur(widgetHandle, true, WindowRadius)
  if placing: startTimer(tkPlacementDone, PlacementDoneMs)
  if kwin and onTop: startTimer(tkKeepAbove, KeepAboveDelayMs)
  if getEnv("NEWSBOARD_SCREENSHOT").len > 0: startTimer(tkScreenshot, parseInt(getEnv("NEWSBOARD_SCREENSHOT_MS", "5000")))

proc finish*() =
  ## After the event loop: no C++ teardown under the worker threads that still wait for jobs.
  exitnow(0)
