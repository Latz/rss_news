## The drawing API of SignalGrid's gfx.nim (cells, rows, text, rectangles, clips, pictures) on QPainter, so FeedMatrix's
## platform-neutral drawing code (../../common/src/feedmatrix/draw) runs unchanged. The painter is the one of the main
## widget's current paintEvent (gfxPaintBegin / gfxPaintEnd); prepared texts are cached in C++ (qtglue.h).
##
## Input:  a font and its size, the widget being painted; places and sizes in pixels with text, colour or picture.
## Output: the drawing on the widget; cw, rh, tOff: cell width, row height and text offset of the font; a bitmap made from
##         pixels.
from std/hashes import hash
import std/os
import ../../../../SignalGrid/common/src/color
export color

const glue = currentSourcePath().parentDir / "qtglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it

proc glueHasFamily(name: cstring): bool {.importcpp: "rg::hasFamily(@)", header: glue.}
proc glueSetFont(family: cstring, px: cdouble) {.importcpp: "rg::setFont(@)", header: glue.}
proc glueCellWidth(): cdouble {.importcpp: "rg::cellWidth()", header: glue.}
proc glueRowHeight(): cdouble {.importcpp: "rg::rowHeight()", header: glue.}
proc glueTextOffset(): cdouble {.importcpp: "rg::textOffset()", header: glue.}
proc glueSetMaxCached(n: cint) {.importcpp: "rg::setMaxCached(@)", header: glue.}
proc glueBeginPaint(widget: pointer) {.importcpp: "rg::beginPaint((QWidget*)#)", header: glue.}
proc glueEndPaint() {.importcpp: "rg::endPaint()", header: glue.}
proc gluePainting(): bool {.importcpp: "(rg::painter() != nullptr)", header: glue.}
proc glueFillRect(x, y, w, h, r, g, b, a: cfloat) {.importcpp: "rg::fillRect(@)", header: glue.}
proc glueStrokeRect(x, y, w, h, r, g, b, a: cfloat) {.importcpp: "rg::strokeRect(@)", header: glue.}
proc glueDot(cx, cy, radius, r, g, b, a: cfloat) {.importcpp: "rg::dot(@)", header: glue.}
proc glueText(x, y: cfloat, s: cstring, len, face: cint, r, g, b, a: cfloat) {.importcpp: "rg::text(@)", header: glue.}
proc glueClipPush(x, y, w, h: cfloat) {.importcpp: "rg::clipPush(@)", header: glue.}
proc glueClipPop() {.importcpp: "rg::clipPop()", header: glue.}
proc glueMakeImage(pixels: pointer, width, height: cint): pointer {.importcpp: "rg::makeImage(@)", header: glue.}
proc glueDrawImage(image: pointer, x, y, w, h: cfloat) {.importcpp: "rg::drawImage(@)", header: glue.}
proc glueFreeImage(image: pointer) {.importcpp: "rg::freeImage(@)", header: glue.}

const FallbackFonts = ["JetBrains Mono", "Cascadia Mono", "DejaVu Sans Mono", "Liberation Mono", "Noto Sans Mono", "Monospace"]

var
  cw*, rh*, tOff*: float32      ## cell width, row height, text y-offset inside a row
  maxLayouts* = 4000            ## prepared texts kept before all are dropped
  fontName: string

proc gfxFont*(name: string, px: float32) =
  ## The four faces of `name` (or the first installed fallback) at `px` logical pixels, and the cell metrics.
  fontName = "Monospace"        # fontconfig's alias: always resolves
  for candidate in @[name] & @FallbackFonts:
    if candidate.len > 0 and glueHasFamily(candidate.cstring):
      fontName = candidate
      break
  glueSetMaxCached(cint(maxLayouts))
  glueSetFont(fontName.cstring, px.cdouble)
  cw = glueCellWidth().float32
  rh = glueRowHeight().float32
  tOff = glueTextOffset().float32

proc gfxName*(): string = fontName

proc gfxInit*(name: string, px: float32): bool =
  gfxFont(name, px)
  true

proc gfxPaintBegin*(widget: pointer) = glueBeginPaint(widget)   ## paintEvent: a painter on the main widget
proc gfxPaintEnd*() = glueEndPaint()

# The target management of the Direct2D version: on Qt the painter of the paintEvent is the target.
proc gfxHasTarget*(): bool = gluePainting()
proc gfxEnsureTarget*(): bool = gluePainting()
proc gfxDropTarget*() = discard
proc gfxResize*(w, h: uint32) =
  discard w; discard h
proc gfxBegin*() = discard
proc gfxEnd*(): bool = true

proc clear*(color: Color) = glueFillRect(-1, -1, 100_000, 100_000, color.r, color.g, color.b, 1)

proc fillRect*(x, y, w, h: float32, color: Color) =
  if w <= 0 or h <= 0: return
  glueFillRect(x, y, w, h, color.r, color.g, color.b, color.a)

proc strokeRect*(x, y, w, h: float32, color: Color) = glueStrokeRect(x, y, w, h, color.r, color.g, color.b, color.a)

proc dot*(cx, cy, r: float32, color: Color) = glueDot(cx, cy, r, color.r, color.g, color.b, color.a)

proc text*(x, y: float32, s: string, color: Color, bold = false, italic = false) =
  ## `y` is the top of the row; the text is vertically centred inside `rh`.
  if s.len == 0: return
  glueText(x, y, s.cstring, cint(s.len), cint(ord(bold) or ord(italic) shl 1), color.r, color.g, color.b, color.a)

proc textR*(xRight, y: float32, s: string, color: Color, bold = false) =
  ## Right-aligned (monospace: width == runes * cw).
  var n = 0
  for ch in s:
    if (ch.ord and 0xC0) != 0x80: inc n
  text(xRight - n.float32 * cw, y, s, color, bold)

proc hline*(x, y, w: float32, color: Color) = fillRect(x, y, w, 1, color)
proc vline*(x, y, h: float32, color: Color) = fillRect(x, y, 1, h, color)

proc clipPush*(x, y, w, h: float32) = glueClipPush(x, y, w, h)
proc clipPop*() = glueClipPop()

# ---------------------------------------------------------------- pictures
proc gfxGeneration*(): int = 1   ## a QImage does not belong to a render target: never made anew

proc gfxBitmap*(pixels: pointer, width, height: int): pointer =
  ## A picture of `width` x `height` premultiplied BGRA pixels (copied); nil when it cannot be made.
  glueMakeImage(pixels, cint(width), cint(height))

proc drawBitmap*(bitmap: pointer, x, y, w, h: float32) =
  ## Scaled into the rectangle (smooth filtering).
  glueDrawImage(bitmap, x, y, w, h)

proc releaseBitmap*(bitmap: pointer) = glueFreeImage(bitmap)
