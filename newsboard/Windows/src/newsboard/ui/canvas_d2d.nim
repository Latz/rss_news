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

proc dc(canvas: WinCanvas): ComP = canvas.gpu.deviceContext
proc brushOf(canvas: WinCanvas, brush: Brush): ComP = canvas.gpu.brushes[brush]

# ---------------------------------------------------------------- primitives of the board view

proc fillRect*(canvas: var WinCanvas, left, top, right, bottom: float32, brush: Brush) =
  fillRect(canvas.dc, left, top, right, bottom, canvas.brushOf(brush))

proc fillRoundedRect*(canvas: var WinCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  fillRoundedRect(canvas.dc, left, top, right, bottom, radius, canvas.brushOf(brush))

proc strokeRoundedRect*(canvas: var WinCanvas, left, top, right, bottom, radius: float32, brush: Brush) =
  strokeRoundedRect(canvas.dc, left, top, right, bottom, radius, canvas.brushOf(brush))

proc fillEllipse*(canvas: var WinCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush) =
  fillEllipse(canvas.dc, centerX, centerY, radiusX, radiusY, canvas.brushOf(brush))

proc strokeEllipse*(canvas: var WinCanvas, centerX, centerY, radiusX, radiusY: float32, brush: Brush, width: float32) =
  strokeEllipse(canvas.dc, centerX, centerY, radiusX, radiusY, canvas.brushOf(brush), width)

proc clearSurface*(canvas: var WinCanvas, rgb: int, alpha: float32) =
  clear(canvas.dc, rgbColor(rgb, alpha))   # translucent: the blurred desktop shows through

proc pushOpacity*(canvas: var WinCanvas, alpha: float32) =
  pushOpacity(canvas.dc, alpha)

proc popOpacity*(canvas: var WinCanvas) =
  popOpacity(canvas.dc)

proc measureRaw*(canvas: var WinCanvas, font: FontRole, text: string): float32 =
  var layout = createLayout(canvas.fonts[font], toU16Z(text), 100000, 1000)
  if layout == nil: return 0
  result = metrics(layout).widthIncludingTrailingWhitespace
  release(layout)

proc textHeightRaw*(canvas: var WinCanvas, font: FontRole, text: string, width: float32): float32 =
  var layout = createLayout(canvas.fonts[font], toU16Z(text), width, 10000)
  if layout == nil: return 0
  result = metrics(layout).height
  release(layout)

proc drawTextRaw*(canvas: var WinCanvas, font: FontRole, text: string, bounds: Box, brush: Brush) =
  var layout = createLayout(canvas.fonts[font], toU16Z(text), bounds.w, bounds.h)
  if layout == nil: return
  pushClip(canvas.dc, bounds.x, bounds.y, bounds.x + bounds.w, bounds.y + bounds.h)
  drawLayout(canvas.dc, bounds.x, bounds.y, layout, canvas.brushOf(brush))
  popClip(canvas.dc)
  release(layout)

proc releaseImages(canvas: var WinCanvas) =
  for gpuImage in canvas.images.mvalues:
    release(gpuImage.brush)
    release(gpuImage.bitmap)
  canvas.images.clear()

proc drawImage*(canvas: var WinCanvas, key: string, image: DecodedImage, x, y, width, height, radius: float32,
                border: Brush): bool =
  ## The picture covers the box, centred; the overflow is cropped by the rounded-rect fill.
  ## (Cached by url and size: the hero and a tooltip may show the same url decoded for different boxes.)
  let key = key & "|" & $image.width & "x" & $image.height
  if not canvas.images.hasKey(key):
    if canvas.images.len >= MaxGpuImages: releaseImages(canvas)
    var gpuImage: ImageGpu
    if not createImageBrush(canvas.dc, image, addr gpuImage.bitmap, addr gpuImage.brush): return false
    canvas.images[key] = gpuImage
  let gpuImage = canvas.images[key]
  setBrushOffset(gpuImage.brush, x - (image.width.float32 - width) / 2, y - (image.height.float32 - height) / 2)
  fillRoundedRect(canvas.dc, x, y, x + width, y + height, radius, gpuImage.brush)
  strokeRoundedRect(canvas.dc, x + 0.5, y + 0.5, x + width - 0.5, y + height - 0.5, radius, canvas.brushOf(border))
  true

# ---------------------------------------------------------------- fonts / device

proc freeFonts*(canvas: var WinCanvas) =
  for font in canvas.fonts.mitems: release(font)
  releaseImages(canvas)   # GPU objects die with the device; the decoded pixels stay in the board state

proc buildFonts*(canvas: var WinCanvas) =
  freeFonts(canvas)
  const fontFamily = "Segoe UI"
  canvas.fonts[frTab]    = createFormat(fontFamily, false, 14, false)
  canvas.fonts[frTitle]  = createFormat(fontFamily, true, 21, false, wrap = true)
  canvas.fonts[frTitleSmall] = createFormat(fontFamily, true, 17, false, wrap = true)   # hero headline that does not fit at full size
  canvas.fonts[frBody]   = createFormat(fontFamily, false, 14.5, false, wrap = true)
  canvas.fonts[frSmall]  = createFormat(fontFamily, false, 12, false)
  canvas.fonts[frRow]    = createFormat(fontFamily, false, 14.5, false)
  canvas.fonts[frBadge]  = createFormat(fontFamily, true, 11, false)
  canvas.fonts[frStatus] = createFormat(fontFamily, false, 11.5, false)
