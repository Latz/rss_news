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
  ## A font is installed.
  ## Input:  name: its name
  ## Output: true: it is
proc glueSetFont(family: cstring, px: cdouble) {.importcpp: "rg::setFont(@)", header: glue.}
  ## Sets the font.
  ## Input:  family: its name; px: its size in logical pixels
  ## Output: the cell metrics below
proc glueCellWidth(): cdouble {.importcpp: "rg::cellWidth()", header: glue.}
  ## The width of a character.
  ## Input:  none
  ## Output: pixels
proc glueRowHeight(): cdouble {.importcpp: "rg::rowHeight()", header: glue.}
  ## The height of a row.
  ## Input:  none
  ## Output: pixels
proc glueTextOffset(): cdouble {.importcpp: "rg::textOffset()", header: glue.}
  ## Where the text starts inside a row.
  ## Input:  none
  ## Output: pixels from the row's top
proc glueSetMaxCached(n: cint) {.importcpp: "rg::setMaxCached(@)", header: glue.}
  ## Limits the prepared texts.
  ## Input:  n: how many are kept
  ## Output: none
proc glueBeginPaint(widget: pointer) {.importcpp: "rg::beginPaint((QWidget*)#)", header: glue.}
  ## Starts drawing on a widget.
  ## Input:  widget: the widget (QWidget*)
  ## Output: none
proc glueEndPaint() {.importcpp: "rg::endPaint()", header: glue.}
  ## Ends drawing.
  ## Input:  none
  ## Output: none
proc gluePainting(): bool {.importcpp: "(rg::painter() != nullptr)", header: glue.}
  ## Drawing is possible now.
  ## Input:  none
  ## Output: true: between begin and end
proc glueFillRect(x, y, w, h, r, g, b, a: cfloat) {.importcpp: "rg::fillRect(@)", header: glue.}
  ## Fills a rectangle.
  ## Input:  x, y, w, h: its place; r, g, b, a: its colour, 0 to 1
  ## Output: the rectangle drawn
proc glueStrokeRect(x, y, w, h, r, g, b, a: cfloat) {.importcpp: "rg::strokeRect(@)", header: glue.}
  ## Draws a rectangle's border, 1 px.
  ## Input:  x, y, w, h: its place; r, g, b, a: its colour, 0 to 1
  ## Output: the border drawn
proc glueDot(cx, cy, radius, r, g, b, a: cfloat) {.importcpp: "rg::dot(@)", header: glue.}
  ## Draws a filled circle.
  ## Input:  cx, cy, radius: its place; r, g, b, a: its colour, 0 to 1
  ## Output: the circle drawn
proc glueText(x, y: cfloat, s: cstring, len, face: cint, r, g, b, a: cfloat) {.importcpp: "rg::text(@)", header: glue.}
  ## Draws a text.
  ## Input:  x, y: the row's place; s, len: the text as UTF-8 and its bytes; face: 1 = bold, 2 = italic, added up; r, g, b, a:
  ##         its colour, 0 to 1
  ## Output: the text drawn
proc glueClipPush(x, y, w, h: cfloat) {.importcpp: "rg::clipPush(@)", header: glue.}
  ## Limits drawing to a rectangle.
  ## Input:  x, y, w, h: its place
  ## Output: none
proc glueClipPop() {.importcpp: "rg::clipPop()", header: glue.}
  ## Ends the last glueClipPush.
  ## Input:  none
  ## Output: none
proc glueMakeImage(pixels: pointer, width, height: cint): pointer {.importcpp: "rg::makeImage(@)", header: glue.}
  ## Makes a picture from pixels.
  ## Input:  pixels: premultiplied BGRA; width, height: its size
  ## Output: the QImage*, nil = failed
proc glueDrawImage(image: pointer, x, y, w, h: cfloat) {.importcpp: "rg::drawImage(@)", header: glue.}
  ## Draws a picture, scaled.
  ## Input:  image: the QImage*; x, y, w, h: its place
  ## Output: the picture drawn
proc glueFreeImage(image: pointer) {.importcpp: "rg::freeImage(@)", header: glue.}
  ## Frees a picture.
  ## Input:  image: the QImage*
  ## Output: none

const FallbackFonts = ["JetBrains Mono", "Cascadia Mono", "DejaVu Sans Mono", "Liberation Mono", "Noto Sans Mono", "Monospace"]

var
  cw*, rh*, tOff*: float32      ## cell width, row height, text y-offset inside a row
  maxLayouts* = 4000            ## prepared texts kept before all are dropped
  fontName: string

proc gfxFont*(name: string, px: float32) =
  ## The four faces of `name` (or the first installed fallback) at `px` logical pixels, and the cell metrics.
  ## Input:  name: the font's name; px: its size
  ## Output: cw, rh, tOff and the font in use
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

proc gfxName*(): string =
  ## The font in use.
  ## Input:  none
  ## Output: its name
  fontName

proc gfxInit*(name: string, px: float32): bool =
  ## Prepares drawing.
  ## Input:  name: the font's name; px: its size
  ## Output: always true
  gfxFont(name, px)
  true

proc gfxPaintBegin*(widget: pointer) =
  ## PaintEvent: a painter on the main widget.
  ## Input:  widget: the main widget (QWidget*)
  ## Output: drawing is possible
  glueBeginPaint(widget)
proc gfxPaintEnd*() =
  ## The paintEvent is over.
  ## Input:  none
  ## Output: drawing is no longer possible
  glueEndPaint()

# The target management of the Direct2D version: on Qt the painter of the paintEvent is the target.
proc gfxHasTarget*(): bool =
  ## Drawing is possible now.
  ## Input:  none
  ## Output: true: inside a paintEvent
  gluePainting()
proc gfxEnsureTarget*(): bool =
  ## The same: Qt makes the target, not the program.
  ## Input:  none
  ## Output: true: inside a paintEvent
  gluePainting()
proc gfxDropTarget*() =
  ## Nothing to do on Qt.
  ## Input:  none
  ## Output: none
  discard
proc gfxResize*(w, h: uint32) =
  ## Nothing to do on Qt.
  ## Input:  w, h: the window's size, not used
  ## Output: none
  discard w; discard h
proc gfxBegin*() =
  ## Nothing to do on Qt.
  ## Input:  none
  ## Output: none
  discard
proc gfxEnd*(): bool =
  ## Ends a frame.
  ## Input:  none
  ## Output: always true: the target cannot be lost
  true

proc clear*(color: Color) =
  ## Fills the whole window.
  ## Input:  color: the colour
  ## Output: the window's background
  glueFillRect(-1, -1, 100_000, 100_000, color.r, color.g, color.b, 1)

proc fillRect*(x, y, w, h: float32, color: Color) =
  ## Fills a rectangle.
  ## Input:  x, y, w, h: its place; color: its colour
  ## Output: the rectangle drawn, nothing for an empty one
  if w <= 0 or h <= 0: return
  glueFillRect(x, y, w, h, color.r, color.g, color.b, color.a)

proc strokeRect*(x, y, w, h: float32, color: Color) =
  ## Draws a rectangle's border, 1 px.
  ## Input:  x, y, w, h: its place; color: its colour
  ## Output: the border drawn
  glueStrokeRect(x, y, w, h, color.r, color.g, color.b, color.a)

proc dot*(cx, cy, r: float32, color: Color) =
  ## Draws a filled circle.
  ## Input:  cx, cy, r: middle and radius; color: its colour
  ## Output: the circle drawn
  glueDot(cx, cy, r, color.r, color.g, color.b, color.a)

proc text*(x, y: float32, s: string, color: Color, bold = false, italic = false) =
  ## `y` is the top of the row; the text is vertically centred inside `rh`.
  ## Input:  x, y: the row's place; s: the text; color, bold, italic: how it is drawn
  ## Output: the text drawn
  if s.len == 0: return
  glueText(x, y, s.cstring, cint(s.len), cint(ord(bold) or ord(italic) shl 1), color.r, color.g, color.b, color.a)

proc textR*(xRight, y: float32, s: string, color: Color, bold = false) =
  ## Right-aligned (monospace: width == runes * cw).
  ## Input:  xRight, y: its right end and the row's top; s: the text; color, bold: how it is drawn
  ## Output: the text drawn
  var n = 0
  for ch in s:
    if (ch.ord and 0xC0) != 0x80: inc n
  text(xRight - n.float32 * cw, y, s, color, bold)

proc hline*(x, y, w: float32, color: Color) =
  ## Draws a horizontal line, 1 px.
  ## Input:  x, y, w: its place; color: its colour
  ## Output: the line drawn
  fillRect(x, y, w, 1, color)
proc vline*(x, y, h: float32, color: Color) =
  ## Draws a vertical line, 1 px.
  ## Input:  x, y, h: its place; color: its colour
  ## Output: the line drawn
  fillRect(x, y, 1, h, color)

proc clipPush*(x, y, w, h: float32) =
  ## Limits drawing to a rectangle until clipPop.
  ## Input:  x, y, w, h: its place
  ## Output: none
  glueClipPush(x, y, w, h)
proc clipPop*() =
  ## Ends the last clipPush.
  ## Input:  none
  ## Output: none
  glueClipPop()

# ---------------------------------------------------------------- pictures
proc gfxGeneration*(): int =
  ## A QImage does not belong to a render target: never made anew.
  ## Input:  none
  ## Output: always 1
  1

proc gfxBitmap*(pixels: pointer, width, height: int): pointer =
  ## A picture of `width` x `height` premultiplied BGRA pixels (copied); nil when it cannot be made.
  ## Input:  pixels, width, height: as above
  ## Output: the bitmap, the caller frees it with releaseBitmap
  glueMakeImage(pixels, cint(width), cint(height))

proc drawBitmap*(bitmap: pointer, x, y, w, h: float32) =
  ## Scaled into the rectangle (smooth filtering).
  ## Input:  bitmap: from gfxBitmap; x, y, w, h: the rectangle
  ## Output: the picture drawn
  glueDrawImage(bitmap, x, y, w, h)

proc releaseBitmap*(bitmap: pointer) =
  ## Frees a bitmap.
  ## Input:  bitmap: from gfxBitmap
  ## Output: none
  glueFreeImage(bitmap)
