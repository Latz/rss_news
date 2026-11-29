## Stand-in for ../../../src/gfx/d2d.nim on Wayland: the Canvas draws with a QPainter on its window (papqt.h), inside
## that window's paintEvent. Units are DIPs = Qt's logical pixels (Qt scales for HiDPI itself).
from std/hashes import hash
import std/os
import com, dwrite
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

type
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  Point2F* = object
    x*, y*: float32

  Canvas* = ref object
    win: int                    ## the window number (qtwin)
    widthPx, heightPx: int      ## logical pixels
    ready*: bool

{.push header: glue.}
proc pqBeginDraw(win: cint): bool {.importcpp: "pq::beginDraw(@)".}
proc pqEndDraw() {.importcpp: "pq::endDraw()".}
proc pqClear(r, g, b, a: cdouble) {.importcpp: "pq::clear(@)".}
proc pqFillRect(l, t, r, b, cr, cg, cb, ca: cdouble) {.importcpp: "pq::fillRect(@)".}
proc pqFillRound(l, t, r, b, radius, cr, cg, cb, ca: cdouble) {.importcpp: "pq::fillRound(@)".}
proc pqStrokeRect(l, t, r, b, width, cr, cg, cb, ca: cdouble) {.importcpp: "pq::strokeRect(@)".}
proc pqDrawText(text: cstring, len: cint, format: pointer, l, t, r, b, cr, cg, cb, ca: cdouble, clip: bool) {.importcpp: "pq::drawText(@)".}
proc pqDrawLayout(x, y: cdouble, layout: pointer, cr, cg, cb, ca: cdouble) {.importcpp: "pq::drawLayout(@)".}
proc pqPushClip(l, t, r, b: cdouble) {.importcpp: "pq::pushClip(@)".}
proc pqPopClip() {.importcpp: "pq::popClip()".}
{.pop.}

func rgba*(red, green, blue: float32, alpha: float32 = 1.0): ColorF = ColorF(r: red, g: green, b: blue, a: alpha)

func rgb8*(hex: uint32, alpha: float32 = 1.0): ColorF =
  ## 0xRRGGBB -> ColorF.
  ColorF(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
         b: float32(hex and 0xFF) / 255, a: alpha)

func rect*(left, top, right, bottom: float32): RectF = RectF(left: left, top: top, right: right, bottom: bottom)

proc newCanvas*(hwnd: pointer, widthPx, heightPx: int, dpi: float32): Canvas =
  ## `hwnd`: the window number (cast to a pointer), sizes in logical pixels.
  discard dpi
  Canvas(win: cast[int](hwnd), widthPx: widthPx, heightPx: heightPx, ready: true)

proc destroy*(canvas: Canvas) = canvas.ready = false
proc recreate*(canvas: Canvas) =
  discard canvas

proc resize*(canvas: Canvas, widthPx, heightPx: int, dpi: float32) =
  discard dpi
  canvas.widthPx = widthPx
  canvas.heightPx = heightPx

func widthDip*(canvas: Canvas): float32 = canvas.widthPx.float32
func heightDip*(canvas: Canvas): float32 = canvas.heightPx.float32

proc beginDraw*(canvas: Canvas) = discard pqBeginDraw(cint(canvas.win))
proc endDraw*(canvas: Canvas): int32 =
  discard canvas
  pqEndDraw()
  0

proc clear*(canvas: Canvas, col: ColorF) =
  discard canvas
  pqClear(col.r, col.g, col.b, col.a)

proc fillRect*(canvas: Canvas, rect: RectF, col: ColorF) =
  discard canvas
  pqFillRect(rect.left, rect.top, rect.right, rect.bottom, col.r, col.g, col.b, col.a)

proc fillRound*(canvas: Canvas, rect: RectF, radius: float32, col: ColorF) =
  discard canvas
  pqFillRound(rect.left, rect.top, rect.right, rect.bottom, radius, col.r, col.g, col.b, col.a)

proc strokeRect*(canvas: Canvas, rect: RectF, width: float32, col: ColorF) =
  discard canvas
  pqStrokeRect(rect.left, rect.top, rect.right, rect.bottom, width, col.r, col.g, col.b, col.a)

proc drawText*(canvas: Canvas, text: string, format: Com, rect: RectF, col: ColorF, clip = false) =
  ## `clip`: the text is cut at the rectangle (grid cells).
  discard canvas
  if text.len == 0: return
  pqDrawText(text.cstring, cint(text.len), format, rect.left, rect.top, rect.right, rect.bottom,
             col.r, col.g, col.b, col.a, clip)

proc drawLayout*(canvas: Canvas, x, y: float32, layout: Com, col: ColorF) =
  discard canvas
  pqDrawLayout(x, y, layout, col.r, col.g, col.b, col.a)

proc pushClip*(canvas: Canvas, rect: RectF) =
  discard canvas
  pqPushClip(rect.left, rect.top, rect.right, rect.bottom)
proc popClip*(canvas: Canvas) =
  discard canvas
  pqPopClip()
