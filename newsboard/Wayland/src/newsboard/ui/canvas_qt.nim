## The QPainter canvas of the board view (see common/ui/boardview.nim for the primitives it needs) and the decoding of
## article pictures with QImage. The painter work is in nbglue.h; app_qt.nim opens the frame (beginFrame / endFrame).
## The fonts are the GTK version's roles in the desktop's UI font family.

from std/hashes import hash
import std/os
import ui/[boardtypes, layout]

const glue = currentSourcePath().parentDir.parentDir / "nbglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue) & staticRead(glue.parentDir.parentDir.parentDir.parentDir.parentDir / "common/Linux/qtwayland/src/qtkit.h")) & " */".}   # a changed header changes this file: Nim recompiles it

type
  FontSpec = object
    sizePx: float
    bold, wrap: bool

  QtCanvas* = object
    colors*: array[Brush, BrushSpec]      ## set from the palette (themecolors.brushSpecs)

const Fonts: array[FontRole, FontSpec] = [
  frTab:    FontSpec(sizePx: 14),
  frTitle:  FontSpec(sizePx: 21, bold: true, wrap: true),
  frTitleSmall: FontSpec(sizePx: 17, bold: true, wrap: true),
  frBody:   FontSpec(sizePx: 14.5, wrap: true),
  frSmall:  FontSpec(sizePx: 12),
  frRow:    FontSpec(sizePx: 14.5),
  frBadge:  FontSpec(sizePx: 11, bold: true),
  frStatus: FontSpec(sizePx: 11.5)]

{.push header: glue.}
proc nbSetFont(role: cint, px: cdouble, bold, wrap: bool) {.importcpp: "nb::setFont(@)".}
proc nbSetOpaque(opaque: bool) {.importcpp: "nb::canvas().opaque = #".}
proc nbBeginFrame(widget: pointer) {.importcpp: "nb::beginFrame((QWidget*)#)".}
proc nbEndFrame() {.importcpp: "nb::endFrame()".}
proc nbFillRect(l, t, r, b: cfloat, rgb: cint, a: cfloat) {.importcpp: "nb::fillRect(@)".}
proc nbFillRounded(l, t, r, b, radius: cfloat, rgb: cint, a: cfloat) {.importcpp: "nb::fillRounded(@)".}
proc nbStrokeRounded(l, t, r, b, radius: cfloat, rgb: cint, a: cfloat) {.importcpp: "nb::strokeRounded(@)".}
proc nbFillEllipse(cx, cy, rx, ry: cfloat, rgb: cint, a: cfloat) {.importcpp: "nb::fillEllipse(@)".}
proc nbStrokeEllipse(cx, cy, rx, ry: cfloat, rgb: cint, a, width: cfloat) {.importcpp: "nb::strokeEllipse(@)".}
proc nbClipWindow(w, h, radius: cfloat) {.importcpp: "nb::clipWindow(@)".}
proc nbClearSurface(rgb: cint, alpha: cfloat) {.importcpp: "nb::clearSurface(@)".}
proc nbPushOpacity(alpha: cfloat) {.importcpp: "nb::pushOpacity(@)".}
proc nbPopOpacity() {.importcpp: "nb::popOpacity()".}
proc nbMeasure(role: cint, text: cstring, len: cint): cfloat {.importcpp: "nb::measure(@)".}
proc nbTextHeight(role: cint, text: cstring, len: cint, width: cfloat): cfloat {.importcpp: "nb::textHeight(@)".}
proc nbDrawText(role: cint, text: cstring, len: cint, x, y, w, h: cfloat, rgb: cint, a: cfloat) {.importcpp: "nb::drawText(@)".}
proc nbDrawImage(key: cstring, pixels: pointer, width, height: cint, x, y, w, h, radius: cfloat): bool {.importcpp: "nb::drawImage(@)".}
proc nbDecodeCover(path: cstring, boxW, boxH: cint, outW, outH: ptr cint): ptr UncheckedArray[byte] {.importcpp: "nb::decodeCover(@)".}
{.pop.}
proc c_free(p: pointer) {.importc: "free", header: "<stdlib.h>".}

proc initFonts*() =
  ## The font of every role (after the QApplication exists: the family is the desktop's UI font).
  for role, spec in Fonts: nbSetFont(cint(ord(role)), spec.sizePx, spec.bold, spec.wrap)

proc setOpaque*(opaque: bool) = nbSetOpaque(opaque)   ## no compositor: the surface cannot be translucent
proc beginFrame*(widget: pointer) = nbBeginFrame(widget)
proc endFrame*() = nbEndFrame()

template spec(canvas: QtCanvas, brush: Brush): untyped = canvas.colors[brush]

# ---------------------------------------------------------------- primitives of the board view

proc fillRect*(canvas: var QtCanvas, left, top, right, bottom: float32, brush: Brush) =
  let s = canvas.spec(brush)
  nbFillRect(left, top, right, bottom, cint(s.rgb), s.alpha)

proc fillRoundedRect*(canvas: var QtCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  let s = canvas.spec(brush)
  nbFillRounded(left, top, right, bottom, radius, cint(s.rgb), s.alpha)

proc strokeRoundedRect*(canvas: var QtCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  let s = canvas.spec(brush)
  nbStrokeRounded(left, top, right, bottom, radius, cint(s.rgb), s.alpha)

proc fillEllipse*(canvas: var QtCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush) =
  let s = canvas.spec(brush)
  nbFillEllipse(centerX, centerY, radiusX, radiusY, cint(s.rgb), s.alpha)

proc strokeEllipse*(canvas: var QtCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush, width: float32) =
  let s = canvas.spec(brush)
  nbStrokeEllipse(centerX, centerY, radiusX, radiusY, cint(s.rgb), s.alpha, width)

proc clipWindow*(canvas: var QtCanvas, width, height, radius: float32) =
  ## Rounded window corners: everything outside stays transparent.
  discard canvas
  nbClipWindow(width, height, radius)

proc clearSurface*(canvas: var QtCanvas, rgb: int, alpha: float32) =
  ## Translucent: the (blurred) desktop shows through.
  discard canvas
  nbClearSurface(cint(rgb), alpha)

proc pushOpacity*(canvas: var QtCanvas, alpha: float32) =
  discard canvas
  nbPushOpacity(alpha)
proc popOpacity*(canvas: var QtCanvas) =
  discard canvas
  nbPopOpacity()

proc measureRaw*(canvas: var QtCanvas, font: FontRole, text: string): float32 =
  discard canvas
  nbMeasure(cint(ord(font)), text.cstring, cint(text.len))

proc textHeightRaw*(canvas: var QtCanvas, font: FontRole, text: string, width: float32): float32 =
  discard canvas
  nbTextHeight(cint(ord(font)), text.cstring, cint(text.len), width)

proc drawTextRaw*(canvas: var QtCanvas, font: FontRole, text: string, bounds: Box, brush: Brush) =
  ## Clipped to `bounds`; single-line fonts centred vertically in the box, wrapping ones from the top.
  let s = canvas.spec(brush)
  nbDrawText(cint(ord(font)), text.cstring, cint(text.len), bounds.x, bounds.y, bounds.w, bounds.h, cint(s.rgb), s.alpha)

# ---------------------------------------------------------------- pictures

proc drawImage*(canvas: var QtCanvas, key: string, image: DecodedImage, x, y, width, height, radius: float32,
                border: Brush): bool =
  ## The picture covers the box, centred; the overflow is cropped by the rounded corners.
  if image.width <= 0 or image.pixels.len < image.width * image.height * 4: return false
  if not nbDrawImage(key.cstring, unsafeAddr image.pixels[0], image.width, image.height, x, y, width, height, radius):
    return false
  strokeRoundedRect(canvas, x + 0.5, y + 0.5, x + width - 0.5, y + height - 0.5, radius, border)
  true

proc decodeImageFile*(path: string, boxWidth, boxHeight: int32): DecodedImage =
  ## Decodes the image file with Qt (JPEG, PNG, WebP, ... through its image plugins; EXIF orientation applied) and
  ## scales it (aspect kept) just far enough to cover boxWidth x boxHeight; the caller crops the overflow.
  ## width == 0 on any failure. Never raises.
  var w, h: cint
  let pixels = nbDecodeCover(path.cstring, boxWidth, boxHeight, addr w, addr h)
  if pixels == nil: return
  result = DecodedImage(width: w, height: h, pixels: newSeq[byte](int(w) * int(h) * 4))
  copyMem(addr result.pixels[0], pixels, result.pixels.len)
  c_free(pixels)
