## The Direct2D / DirectWrite canvas of the board view (see common/ui/boardview.nim for the primitives it needs).
## Owns the device, the fonts and the uploaded pictures; `app.nim` creates the window around it.

import std/tables
import winim/lean
import ./gpu
import ./palette
import ui/[boardtypes, layout]

type
  ImageGpu = object
    bitmap, brush: ComP

  WinCanvas* = object
    gpu*: Gpu
    fonts: array[FontRole, ComP]
    images: Table[string, ImageGpu]   ## uploaded pictures by url; they die with the device
    gpuThemeGen*: int

const MaxGpuImages = 24

proc toU16Z(text: string): seq[uint16] =
  let wide = newWideCString(text)
  result = newSeq[uint16](wide.len + 1)
  for pos in 0 ..< wide.len: result[pos] = cast[uint16](wide[pos])

proc dc(c: WinCanvas): ComP = c.gpu.deviceContext
proc brushOf(c: WinCanvas, brush: Brush): ComP = c.gpu.brushes[brush]

# ---------------------------------------------------------------- primitives of the board view

proc fillRect*(c: var WinCanvas, left, top, right, bottom: float32, brush: Brush) =
  fillRect(c.dc, left, top, right, bottom, c.brushOf(brush))

proc fillRoundedRect*(c: var WinCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  fillRoundedRect(c.dc, left, top, right, bottom, radius, c.brushOf(brush))

proc strokeRoundedRect*(c: var WinCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  strokeRoundedRect(c.dc, left, top, right, bottom, radius, c.brushOf(brush))

proc fillEllipse*(c: var WinCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush) =
  fillEllipse(c.dc, centerX, centerY, radiusX, radiusY, c.brushOf(brush))

proc strokeEllipse*(c: var WinCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush, width: float32) =
  strokeEllipse(c.dc, centerX, centerY, radiusX, radiusY, c.brushOf(brush), width)

proc clearSurface*(c: var WinCanvas, rgb: int, alpha: float32) =
  clear(c.dc, rgbColor(rgb, alpha))   # translucent: the blurred desktop shows through

proc pushOpacity*(c: var WinCanvas, alpha: float32) =
  pushOpacity(c.dc, alpha)

proc popOpacity*(c: var WinCanvas) =
  popOpacity(c.dc)

proc measureRaw*(c: var WinCanvas, font: FontRole, text: string): float32 =
  var layout = createLayout(c.fonts[font], toU16Z(text), 100000, 1000)
  if layout == nil: return 0
  result = metrics(layout).widthIncludingTrailingWhitespace
  release(layout)

proc textHeightRaw*(c: var WinCanvas, font: FontRole, text: string, width: float32): float32 =
  var layout = createLayout(c.fonts[font], toU16Z(text), width, 10000)
  if layout == nil: return 0
  result = metrics(layout).height
  release(layout)

proc drawTextRaw*(c: var WinCanvas, font: FontRole, text: string, bounds: Box, brush: Brush) =
  var layout = createLayout(c.fonts[font], toU16Z(text), bounds.w, bounds.h)
  if layout == nil: return
  pushClip(c.dc, bounds.x, bounds.y, bounds.x + bounds.w, bounds.y + bounds.h)
  drawLayout(c.dc, bounds.x, bounds.y, layout, c.brushOf(brush))
  popClip(c.dc)
  release(layout)

proc releaseImages(c: var WinCanvas) =
  for gpuImage in c.images.mvalues:
    release(gpuImage.brush)
    release(gpuImage.bitmap)
  c.images.clear()

proc drawImage*(c: var WinCanvas, key: string, image: DecodedImage, x, y, width, height, radius: float32,
                border: Brush): bool =
  ## The picture covers the box, centred; the overflow is cropped by the rounded-rect fill.
  ## (Cached by url and size: the hero and a tooltip may show the same url decoded for different boxes.)
  let key = key & "|" & $image.width & "x" & $image.height
  if not c.images.hasKey(key):
    if c.images.len >= MaxGpuImages: releaseImages(c)
    var gpuImage: ImageGpu
    if not createImageBrush(c.dc, image, addr gpuImage.bitmap, addr gpuImage.brush): return false
    c.images[key] = gpuImage
  let gpuImage = c.images[key]
  setBrushOffset(gpuImage.brush, x - (image.width.float32 - width) / 2, y - (image.height.float32 - height) / 2)
  fillRoundedRect(c.dc, x, y, x + width, y + height, radius, gpuImage.brush)
  strokeRoundedRect(c.dc, x + 0.5, y + 0.5, x + width - 0.5, y + height - 0.5, radius, c.brushOf(border))
  true

# ---------------------------------------------------------------- fonts / device

proc freeFonts*(c: var WinCanvas) =
  for font in c.fonts.mitems: release(font)
  releaseImages(c)   # GPU objects die with the device; the decoded pixels stay in the board state

proc buildFonts*(c: var WinCanvas) =
  freeFonts(c)
  const fontFamily = "Segoe UI"
  c.fonts[frTab]    = createFormat(fontFamily, false, 14, false)
  c.fonts[frTitle]  = createFormat(fontFamily, true, 21, false, wrap = true)
  c.fonts[frBody]   = createFormat(fontFamily, false, 14.5, false, wrap = true)
  c.fonts[frSmall]  = createFormat(fontFamily, false, 12, false)
  c.fonts[frRow]    = createFormat(fontFamily, false, 14.5, false)
  c.fonts[frBadge]  = createFormat(fontFamily, true, 11, false)
  c.fonts[frStatus] = createFormat(fontFamily, false, 11.5, false)
