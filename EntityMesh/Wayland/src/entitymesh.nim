## EntityMesh (Linux / Wayland) - one Qt widget (nimqt) around the shared application in
## ../../common/src/entitymesh/app.nim, painted with QPainter (entitymesh/gfx.nim). A frame is drawn only when
## something moves or changed (`platform.requestRedraw`), so an idle window costs no CPU; the widget's events feed the
## app's entry points. Light / dark follows the desktop live through xdg-desktop-portal (Qt's own guess as fallback).
from std/hashes import hash
import std/[os, strutils]
from std/posix import exitnow
import nimqt
import nimqt/[qwidget, qevent, qobject, qapplication, qguiapplication, qicon]
import dbus, desktop, kwinbridge, qtwidgets
import entitymesh/[uitypes, platform, gfx, app, settingsdlg]

nimqt.init

const
  glue = currentSourcePath().parentDir / "entitymesh" / "emglue.h"
  AppId = "de.latz.entitymesh"     # Wayland app id = desktop file name
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

proc qkInitEvents(handler: proc (n: cint) {.cdecl.}) {.importcpp: "qk::initEvents(@)", header: glue.}
proc qkWatchFd(fd: cint, onReady: proc () {.cdecl.}) {.importcpp: "qk::watchFd(@)", header: glue.}
proc qkQtPrefersDark(): bool {.importcpp: "qk::qtPrefersDark()", header: glue.}
proc qkSaveGrab(widget: pointer, path: cstring) {.importcpp: "qk::saveGrab((QWidget*)#, #)", header: glue.}

# event details, straight from C++
proc keyCode(e: ptr QKeyEvent): cint {.importcpp: "#->key()".}
proc keyChar(e: ptr QKeyEvent): cint {.importcpp: "em::keyChar(@)", header: glue.}
proc modifierBits(e: ptr QInputEvent): cint {.importcpp: "(int)#->modifiers().toInt()".}
proc mouseX(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().x()".}
proc mouseY(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().y()".}
proc mouseButton(e: ptr QMouseEvent): cint {.importcpp: "(int)#->button()".}
proc mouseButtons(e: ptr QMouseEvent): cint {.importcpp: "(int)#->buttons().toInt()".}
proc wheelDelta(e: ptr QWheelEvent): cint {.importcpp: "#->angleDelta().y()".}
proc wheelX(e: ptr QWheelEvent): cdouble {.importcpp: "#->position().x()".}
proc wheelY(e: ptr QWheelEvent): cdouble {.importcpp: "#->position().y()".}
proc timerIdOf(e: ptr QTimerEvent): cint {.importcpp: "#->timerId()".}
proc eventType(e: ptr QEvent): cint {.importcpp: "(int)#->type()".}
proc isActiveWindow(widget: pointer): bool {.importcpp: "((QWidget*)#)->isActiveWindow()", header: "<QWidget>".}
proc widgetWidth(widget: pointer): cint {.importcpp: "((QWidget*)#)->width()", header: "<QWidget>".}
proc widgetHeight(widget: pointer): cint {.importcpp: "((QWidget*)#)->height()", header: "<QWidget>".}
proc widgetClose(widget: pointer) {.importcpp: "((QWidget*)#)->close()", header: "<QWidget>".}

const
  CtrlBit = 0x04000000
  AltBit = 0x08000000
  LeftButton = 1
  BackButton = 8                   # Qt::BackButton (the mouse's "back" button)
  ActivationChange = 99            # QEvent::ActivationChange
  # Qt::Key
  KeyEscape = 0x01000000
  KeyBackspace = 0x01000003
  KeyReturn = 0x01000004
  KeyEnter = 0x01000005
  KeyHome = 0x01000010
  KeyLeft = 0x01000012
  KeyUp = 0x01000013
  KeyDown = 0x01000015
  KeyPgUp = 0x01000016
  KeyPgDn = 0x01000017
  KeyF1 = 0x01000030
  KeyF5 = 0x01000034

var
  lastW, lastH = -1
  systemLook: Appearance
  themeDark = true

proc keyOf(code: int): Key =
  case code
  of KeyEscape: kEscape
  of KeyBackspace: kBackspace
  of KeyHome: kHome
  of KeyUp: kUp
  of KeyDown: kDown
  of KeyPgUp: kPgUp
  of KeyPgDn: kPgDn
  of KeyF5: kF5
  of KeyF1, 'H'.ord: kHelp
  of ' '.ord: kSpace
  of 'R'.ord: kR
  of 'N'.ord: kN
  of 'G'.ord: kG
  of 'C'.ord: kC
  of 'T'.ord: kT
  of 'V'.ord: kV
  of 'K'.ord: kK
  of 'D'.ord: kD
  of 'L'.ord: kL
  of 'E'.ord: kE
  of 'M'.ord: kM
  of 'A'.ord: kA
  of 'W'.ord: kW
  of '+'.ord, '='.ord: kPlus
  of '-'.ord: kMinus
  of '1'.ord: kType1
  of '2'.ord: kType2
  of '3'.ord: kType3
  of '4'.ord: kType4
  of '5'.ord: kType5
  of '6'.ord: kType6
  else: kNone

proc textKey(code: int): Key =
  ## The keys the list's search field understands besides characters.
  case code
  of KeyReturn, KeyEnter: kEnter
  of KeyEscape: kEscape
  of KeyBackspace: kBackspace
  of KeyUp: kUp
  of KeyDown: kDown
  of KeyPgUp: kPgUp
  of KeyPgDn: kPgDn
  else: kNone

proc applyTheme() =
  let dark = systemLook.prefersDark(qkQtPrefersDark())
  if dark != themeDark:
    themeDark = dark
    appSetDark(dark)

proc handleBus() =
  busProcess()
  for incoming in busTake():
    if incoming.signal and systemLook.appearanceChanged(incoming): applyTheme()

proc onBusReady() {.cdecl.} = handleBus()

inheritQObject(MeshWidget, QWidget):
  override paintEvent(e: ptr QPaintEvent):
    let (w, h) = (widgetWidth(cast[pointer](this)).int, widgetHeight(cast[pointer](this)).int)
    if w != lastW or h != lastH:
      (lastW, lastH) = (w, h)
      appResize(w.float32, h.float32)
    gInPaint = true
    gfxPaintBegin(cast[pointer](this))
    appRender()
    gfxPaintEnd()
    gInPaint = false

  override resizeEvent(e: ptr QResizeEvent):
    requestRedraw()

  override keyPressEvent(e: ptr QKeyEvent):
    let code = keyCode(e).int
    let mods = modifierBits(cast[ptr QInputEvent](e)).int
    if (mods and AltBit) != 0 and code == KeyLeft:          # Alt+Left: back
      goBack()
      return
    if (mods and (CtrlBit or AltBit)) != 0: return           # leave shortcuts to the desktop
    let character = keyChar(e).int
    if appWantsText() or character == '/'.ord:              # text input: the search field of the list
      let key = textKey(code)
      if key != kNone: appKey(key)
      elif character >= 0x20 and character != 0x7F: appChar(character)
      return
    let key = keyOf(code)
    if key != kNone: appKey(key)

  override mousePressEvent(e: ptr QMouseEvent):
    if mouseButton(e) == LeftButton: appMouseDown(mouseX(e).float32, mouseY(e).float32)

  override mouseDoubleClickEvent(e: ptr QMouseEvent):
    if mouseButton(e) == LeftButton: appDblClick(mouseX(e).float32, mouseY(e).float32)

  override mouseReleaseEvent(e: ptr QMouseEvent):
    case mouseButton(e)
    of LeftButton:
      let ctrl = (modifierBits(cast[ptr QInputEvent](e)) and CtrlBit) != 0
      appMouseUp(mouseX(e).float32, mouseY(e).float32, ctrl)
    of BackButton: goBack()
    else: discard

  override mouseMoveEvent(e: ptr QMouseEvent):
    appMouseMove(mouseX(e).float32, mouseY(e).float32, (mouseButtons(e) and LeftButton) != 0)

  override leaveEvent(e: ptr QEvent):
    appMouseLeave()

  override wheelEvent(e: ptr QWheelEvent):
    let delta = wheelDelta(e).int
    if delta != 0:
      let ctrl = (modifierBits(cast[ptr QInputEvent](e)) and CtrlBit) != 0
      appWheel(delta.float32 / 120, wheelX(e).float32, wheelY(e).float32, ctrl)

  override changeEvent(e: ptr QEvent):
    if eventType(e) == ActivationChange and isActiveWindow(cast[pointer](this)): appActivate()

  override timerEvent(e: ptr QTimerEvent):
    let id = timerIdOf(e)
    timerFired(id)

  override closeEvent(e: ptr QCloseEvent):
    appShutdown()

proc screenshotLater(widget: pointer) =
  ## tests: the window as a PNG after ENTITYMESH_SCREENSHOT_MS, then quit.
  let path = getEnv("ENTITYMESH_SCREENSHOT")
  var ms = 5000
  try: ms = parseInt(getEnv("ENTITYMESH_SCREENSHOT_MS", "5000"))
  except ValueError: discard
  runLater(proc () =
    qkSaveGrab(widget, path.cstring)
    widgetClose(widget), ms)

proc main() =
  setAppId(AppId)
  let application = newQApplication(commandLineParams())
  static_QGuiApplication_setDesktopFileName(Q AppId)           # Wayland app id: taskbar entry, KWin rules, icon
  static_QCoreApplication_setApplicationName(Q "entitymesh")
  static_QGuiApplication_setApplicationDisplayName(Q "EntityMesh")
  static_QGuiApplication_setWindowIcon(static_QIcon_fromTheme(Q AppId))
  initWidgetKit()
  qkInitEvents(onEvent)
  if busOpen():
    discard watchAppearance()
    systemLook = readAppearance()
    qkWatchFd(busFd().cint, onBusReady)
  themeDark = systemLook.prefersDark(qkQtPrefersDark())
  appSetDark(themeDark)

  let widget = newMeshWidget()
  gWidget = cast[pointer](widget)
  settingsParent = gWidget
  gTimerHandler = appTimer
  gUiHandler = appUiMsg
  widget.setWindowTitle(Q "EntityMesh")
  widget.setMouseTracking(true)
  widget.setFocusPolicy(Qt_FocusPolicy.StrongFocus)
  widget.setAttribute(WA_OpaquePaintEvent, true)
  widget.setMinimumSize(640, 420)
  widget.resize(1360, 860)
  appInit()
  widget.show()
  if getEnv("ENTITYMESH_SCREENSHOT").len > 0: screenshotLater(gWidget)
  discard application.exec()
  busClose()
  exitnow(0)   # the worker thread may still sleep in poll(): no C++ teardown under it

nimqt.insertAllSlotImplementations

when isMainModule:
  main()
