## Stand-in for ../../../Windows/win32/d2d.nim on Wayland: the same drawing calls on QPainter (mycelqt.h). The frame is
## drawn into a backbuffer image in physical pixels (painters work in DIPs through its device pixel ratio); `present`
## copies it onto the window and paces the loop: 60 frames per second for two seconds after any input, 30 otherwise
## (on Windows: Present with VSync).
from std/hashes import hash
import std/[math, monotimes, os, times]
import com
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  Matrix3x2* = object
    m11*, m12*, m21*, m22*, dx*, dy*: float32
  Point2F* = object
    x*, y*: float32

  Gfx* = ref object
    ## Grafikkontext: Backbuffer in Fenstergroesse, Zaehler fuer den Debug-Overlay.
    widthPx*, heightPx*: int
    dpi*: float32
    drawCalls*: int  ## Zeichenaufrufe des laufenden Frames
    epochCounter: int
    ready*: bool     ## immer true (kein Geraeteverlust bei QPainter)
    lastPresent: MonoTime

  PathBuilder* = object
    ## Sammelt offene Bezier-Figuren (QPainterPath).
    path: pointer

const
  GlowBuckets* = 12           ## Anzahl vorberechneter Glow-Farbtoene
  IdentityMatrix* = Matrix3x2(m11: 1, m22: 1)

{.push header: glue.}
proc mqResizeBackbuffer(widthPx, heightPx: cint, ratio: cdouble) {.importcpp: "mq::resizeBackbuffer(@)".}
proc mqBeginDraw() {.importcpp: "mq::beginDraw()".}
proc mqEndDraw() {.importcpp: "mq::endDraw()".}
proc mqPresent() {.importcpp: "mq::present()".}
proc mqFrameMs(): cint {.importcpp: "mq::frameMs()".}
proc mqClear(r, g, b, a: cdouble) {.importcpp: "mq::clear(@)".}
proc mqSetColor(r, g, b, a: cdouble) {.importcpp: "mq::setColor(@)".}
proc mqSetTransform(m11, m12, m21, m22, dx, dy: cdouble) {.importcpp: "mq::setTransform(@)".}
proc mqFillRect(l, t, r, b: cdouble) {.importcpp: "mq::fillRect(@)".}
proc mqFillEllipse(x, y, rx, ry: cdouble) {.importcpp: "mq::fillEllipse(@)".}
proc mqStrokeRect(l, t, r, b, width: cdouble) {.importcpp: "mq::strokeRect(@)".}
proc mqDrawText(text: cstring, len: cint, format: pointer, l, t, r, b: cdouble) {.importcpp: "mq::drawText(@)".}
proc mqDrawLayout(x, y: cdouble, layout: pointer) {.importcpp: "mq::drawLayout(@)".}
proc mqNewPath(): pointer {.importcpp: "mq::newPath()".}
proc mqMoveTo(path: pointer, x, y: cdouble) {.importcpp: "mq::moveTo(@)".}
proc mqCubicTo(path: pointer, c1x, c1y, c2x, c2y, x, y: cdouble) {.importcpp: "mq::cubicTo(@)".}
proc mqStrokePath(path: pointer, width: cdouble) {.importcpp: "mq::strokePath(@)".}
proc mqAddGlowStops(stops: ptr cdouble, n: cint) {.importcpp: "mq::addGlowStops(@)".}
proc mqFillGlow(bucket: cint, cx, cy, radius, opacity: cdouble) {.importcpp: "mq::fillGlow(@)".}
proc mqPushClip(l, t, r, b: cdouble) {.importcpp: "mq::pushClip(@)".}
proc mqPopClip() {.importcpp: "mq::popClip()".}
proc mqCreateOffscreen(): pointer {.importcpp: "mq::createOffscreen()".}
proc mqBeginOffscreen(image: pointer) {.importcpp: "mq::beginOffscreen(@)".}
proc mqDrawOffscreen(image: pointer, width, height: cdouble) {.importcpp: "mq::drawOffscreen(@)".}
{.pop.}

func rgba*(red, gfx, blue: float32, alpha: float32 = 1.0): ColorF =
  ColorF(r: red, g: gfx, b: blue, a: alpha)

func dipWidth*(gfx: Gfx): float32 = gfx.widthPx.float32 * 96.0'f32 / gfx.dpi
  ## Breite des Zeichenbereichs in DIPs.

func dipHeight*(gfx: Gfx): float32 = gfx.heightPx.float32 * 96.0'f32 / gfx.dpi
  ## Hoehe des Zeichenbereichs in DIPs.

func hsv*(h, saturation, value: float32, alpha: float32 = 1.0): ColorF =
  ## HSV (h in 0..1) nach RGB.
  let sector = (h - floor(h)) * 6.0'f32
  let i = sector.int
  let fraction = sector - i.float32
  let path = value * (1 - saturation)
  let second = value * (1 - saturation * fraction)
  let third = value * (1 - saturation * (1 - fraction))
  case i mod 6
  of 0: rgba(value, third, path, alpha)
  of 1: rgba(second, value, path, alpha)
  of 2: rgba(path, value, third, alpha)
  of 3: rgba(path, second, value, alpha)
  of 4: rgba(third, path, value, alpha)
  else: rgba(value, path, second, alpha)

proc createGlowBrushes() =
  ## Je Farbton-Bucket ein Radial-Gradient (Mitte hell, aussen transparent), wie unter Windows.
  for i in 0 ..< GlowBuckets:
    let h = (i.float32 + 0.5'f32) / GlowBuckets.float32
    let colors = [hsv(h, 0.40'f32, 1.0'f32, 0.80'f32), hsv(h, 0.55'f32, 1.0'f32, 0.32'f32),
                  hsv(h, 0.65'f32, 0.95'f32, 0.09'f32), hsv(h, 0.70'f32, 0.90'f32, 0.0'f32)]
    var stops: array[16, cdouble]
    for k, color in colors:
      (stops[4 * k], stops[4 * k + 1], stops[4 * k + 2], stops[4 * k + 3]) = (color.r.cdouble, color.g.cdouble, color.b.cdouble, color.a.cdouble)
    mqAddGlowStops(addr stops[0], 4)

proc newGfx*(hwnd: pointer, widthPx, heightPx: int, dpi: float32): Gfx =
  discard hwnd
  result = Gfx(widthPx: widthPx, heightPx: heightPx, dpi: dpi, ready: true, lastPresent: getMonoTime())
  mqResizeBackbuffer(cint(widthPx), cint(heightPx), dpi / 96)
  createGlowBrushes()

proc destroy*(gfx: Gfx) =
  discard gfx

proc recreate*(gfx: Gfx) =
  ## Unter Windows: Geraeteverlust. Hier nur ein frischer Backbuffer.
  mqResizeBackbuffer(cint(gfx.widthPx), cint(gfx.heightPx), gfx.dpi / 96)
  inc gfx.epochCounter

proc resize*(gfx: Gfx, widthPx, heightPx: int, dpi: float32) =
  (gfx.widthPx, gfx.heightPx, gfx.dpi) = (widthPx, heightPx, dpi)
  mqResizeBackbuffer(cint(widthPx), cint(heightPx), dpi / 96)
  inc gfx.epochCounter

when defined(mqTrace):
  var traceDraw, tracePresent, traceGlow, traceEllipse, traceText, traceLayout, traceRect: float
  var traceFrames = 0
  var traceDrawStart, traceGlowStart: MonoTime
  template ms(start: MonoTime): float = (getMonoTime() - start).inNanoseconds.float / 1e6

proc beginDraw*(gfx: Gfx) =
  gfx.drawCalls = 0
  when defined(mqTrace): traceDrawStart = getMonoTime()
  mqBeginDraw()

proc endDraw*(gfx: Gfx): int32 =
  discard gfx
  mqEndDraw()
  when defined(mqTrace): traceDraw += ms(traceDrawStart)
  0

proc present*(gfx: Gfx): int32 =
  ## Zeigt den Frame an und haelt den Bildtakt (~60 FPS).
  when defined(mqTrace):
    let start = getMonoTime()
    mqPresent()
    tracePresent += ms(start)
    inc traceFrames
    if traceFrames == 120:
      stderr.writeLine "per frame: draw ", traceDraw / 120, " (glow ", traceGlow / 120, " ellipse ", traceEllipse / 120,
        " text ", traceText / 120, " layout ", traceLayout / 120, " rect ", traceRect / 120, ") present ", tracePresent / 120
      (traceDraw, tracePresent, traceGlow, traceEllipse, traceText, traceLayout, traceRect, traceFrames) = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0)
  else:
    mqPresent()
  let spent = (getMonoTime() - gfx.lastPresent).inMilliseconds
  let frameMs = mqFrameMs()            # 16 ms nach Eingaben, sonst 33 ms (Windows wartet in Present auf VSync)
  if spent < frameMs: sleep(int(frameMs - spent))
  gfx.lastPresent = getMonoTime()
  0

proc clear*(gfx: Gfx, color: ColorF) =
  discard gfx
  mqClear(color.r, color.g, color.b, color.a)

proc setColor*(gfx: Gfx, color: ColorF) =
  discard gfx
  mqSetColor(color.r, color.g, color.b, color.a)
  ## Farbe (inkl. Alpha) der folgenden Zeichenaufrufe.

proc setTransform*(gfx: Gfx, matrix: Matrix3x2) =
  discard gfx
  mqSetTransform(matrix.m11, matrix.m12, matrix.m21, matrix.m22, matrix.dx, matrix.dy)

proc fillRect*(gfx: Gfx, rect: RectF) =
  when defined(mqTrace): traceGlowStart = getMonoTime()
  mqFillRect(rect.left, rect.top, rect.right, rect.bottom)
  when defined(mqTrace): traceRect += ms(traceGlowStart)
  inc gfx.drawCalls

proc fillEllipse*(gfx: Gfx, x, y, radiusX, radiusY: float32) =
  when defined(mqTrace): traceGlowStart = getMonoTime()
  mqFillEllipse(x, y, radiusX, radiusY)
  when defined(mqTrace): traceEllipse += ms(traceGlowStart)
  inc gfx.drawCalls

proc drawText*(gfx: Gfx, text: string, format: Com, rect: RectF) =
  ## Zeichnet Text ohne Cache (umbrochen auf die Breite von `rect`; nur fuer HUD/Debug).
  if text.len == 0: return
  when defined(mqTrace): traceGlowStart = getMonoTime()
  mqDrawText(text.cstring, cint(text.len), format, rect.left, rect.top, rect.right, rect.bottom)
  when defined(mqTrace): traceText += ms(traceGlowStart)
  inc gfx.drawCalls

proc drawLayout*(gfx: Gfx, x, y: float32, layout: Com) =
  ## Zeichnet ein gecachtes Textlayout.
  when defined(mqTrace): traceGlowStart = getMonoTime()
  mqDrawLayout(x, y, layout)
  when defined(mqTrace): traceLayout += ms(traceGlowStart)
  inc gfx.drawCalls

proc newPath*(gfx: Gfx): PathBuilder =
  discard gfx
  PathBuilder(path: mqNewPath())
proc beginFigure*(path: PathBuilder, x, y: float32) = mqMoveTo(path.path, x, y)
proc bezierTo*(path: PathBuilder, c1x, c1y, c2x, c2y, x, y: float32) = mqCubicTo(path.path, c1x, c1y, c2x, c2y, x, y)
proc endFigure*(path: PathBuilder) =
  discard path   ## offene Figur: der naechste beginFigure startet eine neue

proc finish*(path: var PathBuilder): Com =
  ## Liefert die Geometrie (Aufrufer gibt frei).
  result = path.path
  path.path = nil

proc drawGeometry*(gfx: Gfx, geometry: Com, width: float32) =
  ## Zeichnet die Kontur einer Geometrie (Breite im Welt-Massstab, wie Direct2D).
  mqStrokePath(geometry, width)
  inc gfx.drawCalls

proc fillGlow*(gfx: Gfx, bucket: int, cx, cy, radius, opacity: float32) =
  ## Zeichnet einen weichen Glow (Radial-Gradient) um (cx, cy).
  when defined(mqTrace): traceGlowStart = getMonoTime()
  mqFillGlow(cint(bucket mod GlowBuckets), cx, cy, radius, opacity)
  when defined(mqTrace): traceGlow += ms(traceGlowStart)
  inc gfx.drawCalls

proc pushClip*(gfx: Gfx, rect: RectF) =
  discard gfx
  mqPushClip(rect.left, rect.top, rect.right, rect.bottom)
proc popClip*(gfx: Gfx) =
  discard gfx
  mqPopClip()

proc strokeRect*(gfx: Gfx, rect: RectF, width: float32 = 1.0) =
  mqStrokeRect(rect.left, rect.top, rect.right, rect.bottom, width)
  inc gfx.drawCalls

proc epoch*(gfx: Gfx): int = gfx.epochCounter
  ## Steigt bei Resize: gecachte Bitmaps sind dann ungueltig.

proc createOffscreen*(gfx: Gfx): Com =
  discard gfx
  result = mqCreateOffscreen()
  ## Bitmap in Fenstergroesse (Aufrufer gibt frei).

proc beginOffscreen*(gfx: Gfx, bitmap: Com) =
  discard gfx
  mqBeginOffscreen(bitmap)
  ## Leitet das Zeichnen in `bitmap` um (nicht innerhalb des Haupt-Frames).

proc endOffscreen*(gfx: Gfx): int32 =
  discard gfx
  mqEndDraw()
  0

proc drawOffscreen*(gfx: Gfx, bitmap: Com) =
  ## Blittet eine Offscreen-Bitmap deckungsgleich ueber den ganzen Bereich.
  mqDrawOffscreen(bitmap, gfx.dipWidth, gfx.dipHeight)
  inc gfx.drawCalls
