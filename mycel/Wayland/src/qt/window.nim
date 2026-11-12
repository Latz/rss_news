## Stand-in for ../../../Windows/win32/window.nim on Wayland: the frameless Qt window (mycelqt.h), the event pump and
## the input state the main loop consumes per frame, with the same click / drag logic (../../../Windows/pointer.nim).
## Positions are reported in physical pixels with `dpi` = 96 x the device pixel ratio, as the Win32 window does; keys
## arrive as the Windows virtual-key codes myzel.nim checks (VK_*).
from std/hashes import hash
import std/[os, nativesockets, strutils, unicode]
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it
import pointer as clicklogic   # ../../../Windows/pointer.nim (Klick oder Drag); der Name verdeckte sonst den Typ

type
  KeyEvent* = object
    vk*: int
    ctrl*, shift*: bool

  InputState* = object
    hwnd*: pointer
    widthPx*, heightPx*: int
    dpi*: float32
    mouseX*, mouseY*: int       ## letzte Mausposition (physische Pixel)
    wheelNotches*: float32      ## aufsummierte Rad-Schritte seit letztem Frame
    wheelX*, wheelY*: int       ## Mausposition beim letzten Raddrehen
    dragDx*, dragDy*: int       ## aufsummierte Drag-Bewegung seit letztem Frame
    clicked*: bool              ## Linksklick (ohne nennenswerte Bewegung)
    clickX*, clickY*: int
    resized*: bool
    minimized*: bool
    quit*: bool
    keys*: seq[KeyEvent]        ## gedrueckte Tasten (inkl. Auto-Repeat)
    text*: string               ## eingegebener Text (UTF-8) seit dem letzten Frame
    pressed*: bool              ## Linke Maustaste wurde gedrueckt
    pressX*, pressY*: int

  QueuedEvent {.importcpp: "mq::Event", header: glue.} = object
    kind, x, y, key, ctrl, shift, buttons: cint
    delta: cdouble

const
  TitleBarDip* = 32'f32        ## Hoehe der eigenen Titelleiste
  CaptionButtonDip* = 46'f32   ## Breite je Fensterknopf (Minimieren, Maximieren, Schliessen)
  CornerRadiusDip* = 12'f32    ## Rundung der Fensterecken
  # Windows-Codes (virtual keys), wie myzel.nim sie prueft
  VK_BACK* = 0x08
  VK_TAB* = 0x09
  VK_RETURN* = 0x0D
  VK_CONTROL* = 0x11
  VK_ESCAPE* = 0x1B
  VK_SPACE* = 0x20
  VK_END* = 0x23
  VK_HOME* = 0x24
  VK_LEFT* = 0x25
  VK_UP* = 0x26
  VK_RIGHT* = 0x27
  VK_DOWN* = 0x28
  VK_DELETE* = 0x2E
  VK_F1* = 0x70
  VK_F11* = 0x7A
  VK_F12* = 0x7B
  EvMove = 1
  EvPress = 2
  EvRelease = 3
  EvWheel = 4
  EvKey = 5
  EvResize = 6
  EvClose = 7

{.push header: glue.}
proc mqCreateWindow(title: cstring, width, height: cint) {.importcpp: "mq::createWindow(@)".}
proc mqProcessEvents() {.importcpp: "mq::processEvents()".}
proc mqNextEvent(event: ptr QueuedEvent): bool {.importcpp: "mq::nextEvent(@)".}
proc mqEventText(event: ptr QueuedEvent): cstring {.importcpp: "mq::eventText(@)".}
proc mqLogicalWidth(): cdouble {.importcpp: "mq::logicalWidth()".}
proc mqLogicalHeight(): cdouble {.importcpp: "mq::logicalHeight()".}
proc mqPixelRatio(): cdouble {.importcpp: "mq::pixelRatio()".}
proc mqIsMaximized(): bool {.importcpp: "mq::isMaximized()".}
proc mqIsMinimized(): bool {.importcpp: "mq::isMinimized()".}
proc mqMinimize() {.importcpp: "mq::minimize()".}
proc mqToggleMaximize() {.importcpp: "mq::toggleMaximize()".}
proc mqClose() {.importcpp: "mq::close()".}
proc mqCtrlDown(): bool {.importcpp: "mq::ctrlDown()".}
proc mqClipboardText(): cstring {.importcpp: "mq::clipboardText()".}
proc mqOpenUrl(url: cstring) {.importcpp: "mq::openUrl(@)".}
proc mqErrorBox(text: cstring) {.importcpp: "mq::errorBox(@)".}
proc mqWindow(): pointer {.importcpp: "(void*)mq::window()".}
{.pop.}
proc cFree(p: cstring) {.importc: "free", header: "<stdlib.h>".}

proc takeString(p: cstring): string =
  result = $p
  cFree(p)

var input*: InputState
var tracker = initTracker(8)

proc updateGeometry() =
  ## Groesse in physischen Pixeln und DPI (96 x Geraete-Pixelverhaeltnis) aus dem Fenster.
  let ratio = mqPixelRatio()
  input.dpi = float32(96 * ratio)
  input.widthPx = max(int(mqLogicalWidth() * ratio + 0.5), 1)
  input.heightPx = max(int(mqLogicalHeight() * ratio + 0.5), 1)
  tracker.threshold = dragThreshold(4, input.dpi.float)   # wie Windows: SM_CXDRAG (4) doppelt, DPI-skaliert

proc createMainWindow*(title: string, widthDip, heightDip: int): pointer =
  mqCreateWindow(title.cstring, cint(widthDip), cint(heightDip))
  input.hwnd = mqWindow()
  mqProcessEvents()
  updateGeometry()
  input.hwnd

proc vkOf(qtKey: int): int =
  ## Qt::Key -> Windows-Code (0 = uninteressant).
  case qtKey
  of 0x01000003: VK_BACK
  of 0x01000001: VK_TAB
  of 0x01000004, 0x01000005: VK_RETURN
  of 0x01000000: VK_ESCAPE
  of 0x01000007: VK_DELETE
  of 0x01000010: VK_HOME
  of 0x01000011: VK_END
  of 0x01000012: VK_LEFT
  of 0x01000013: VK_UP
  of 0x01000014: VK_RIGHT
  of 0x01000015: VK_DOWN
  of 0x01000030 .. 0x0100003B: VK_F1 + (qtKey - 0x01000030)   # F1 .. F12
  of 0x20, 0x30 .. 0x39, 0x41 .. 0x5A: qtKey                    # Leertaste, Ziffern, Buchstaben (Grossbuchstaben)
  else: 0

proc pumpMessages*() =
  ## Verarbeitet alle anstehenden Fenster-Ereignisse ohne zu blockieren.
  mqProcessEvents()
  var event: QueuedEvent
  let ratio = mqPixelRatio()
  if abs(float32(96 * ratio) - input.dpi) > 0.01:    # anderer Bildschirm, andere Skalierung
    updateGeometry()
    input.resized = true
  input.minimized = mqIsMinimized()
  while mqNextEvent(addr event):
    let x = int(event.x.float * ratio + 0.5)
    let y = int(event.y.float * ratio + 0.5)
    case event.kind
    of EvMove:
      let (dx, dy) = tracker.move(x, y)   # erst nach Ueberschreiten der Schwelle != 0
      input.dragDx += dx
      input.dragDy += dy
      input.mouseX = x
      input.mouseY = y
    of EvPress:
      input.pressed = true
      (input.pressX, input.pressY) = (x, y)
      tracker.press(x, y)
    of EvRelease:
      if tracker.isDown and tracker.release() == peClick:
        input.clicked = true
        (input.clickX, input.clickY) = (x, y)
    of EvWheel:
      (input.wheelX, input.wheelY) = (x, y)
      input.wheelNotches += event.delta.float32
    of EvKey:
      let vk = vkOf(event.key.int)
      if vk != 0: input.keys.add KeyEvent(vk: vk, ctrl: event.ctrl != 0, shift: event.shift != 0)
      for rune in takeString(mqEventText(addr event)).runes:   # Steuerzeichen (Backspace, Enter, Strg+X) nicht
        if rune.int >= 32 and rune.int != 127: input.text.add rune.toUTF8
    of EvResize:
      updateGeometry()
      input.resized = true
    of EvClose:
      input.quit = true
    else: discard

proc beginFrame*() =
  ## Setzt die Pro-Frame-Akkumulatoren zurueck (nach dem Konsumieren aufrufen).
  input.wheelNotches = 0
  input.dragDx = 0
  input.dragDy = 0
  input.clicked = false
  input.resized = false
  input.keys.setLen(0)
  input.text.setLen(0)
  input.pressed = false

proc clipboardText*(): string = takeString(mqClipboardText())
  ## Text aus der Zwischenablage; "" wenn keiner da ist.

proc openUrl*(url: string) =
  ## Oeffnet einen http(s)-Link im Standardbrowser (nur auf ausdruecklichen Klick).
  if url.startsWith("http://") or url.startsWith("https://"): mqOpenUrl(url.cstring)

# --- Fensterbefehle fuer myzel.nim -------------------------------------------------------------

proc ctrlDown*(): bool = mqCtrlDown()
proc isMaximized*(): bool = mqIsMaximized()
proc minimizeWindow*() = mqMinimize()
proc toggleMaximize*() = mqToggleMaximize()
proc closeWindow*() = mqClose()
proc machineName*(): string = getHostname()
proc errorBox*(text: string) = mqErrorBox(text.cstring)
