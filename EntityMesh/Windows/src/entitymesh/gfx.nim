## Direct2D/DirectWrite drawing for common/src/entitymesh/app.nim: the immediate-mode primitives it calls, the fonts and
## the render target of the window (wingpu: D3D11 + Direct2D device context + DirectComposition swapchain). The window
## code calls `gfxInit` once and `gfxResize` / `gfxResume` / `gfxSetDpi` when the window changes.
import std/[tables, math]
import winim/lean
import d2d except rgb, rect
from wingpu import nil
import entitymesh/[uitypes, platform, glass, trace]

var
  gpu: wingpu.Gpu
  dwF: Com
  rt, br: Com
  fonts: array[FontId, Com]
  pxW, pxH = 1'i32                   # client size in pixels
  occluded = false                   # the last Present found the window hidden: do not spin the paint loop
  layouts: Table[(string, FontId, int32, int32), (Com, int)]   # shaped texts by (text, font, box size): layout, last frame
  frameNo = 0

proc toD(color: Color): D2DColor = D2DColor(r: color.r, g: color.g, b: color.b, a: color.a)
proc toR(r: Box): D2DRect = D2DRect(left: r.left, top: r.top, right: r.right, bottom: r.bottom)

proc gfxInit*(): bool =
  ## DirectWrite and the fonts; false when DirectWrite is missing.
  dwF = createDWriteFactory()
  if dwF == nil: return false
  fonts[fTitle] = createTextFormat(dwF, "Segoe UI", 16, weightSemiBold, alignLeading, false)
  fonts[fHead] = createTextFormat(dwF, "Segoe UI", 13, weightSemiBold, alignLeading, false)
  fonts[fBody] = createTextFormat(dwF, "Segoe UI", 12.5, weightRegular, alignLeading)
  fonts[fSmall] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignLeading, false)
  fonts[fLabel] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignCenter, false)
  fonts[fLabelB] = createTextFormat(dwF, "Segoe UI", 12.5, weightSemiBold, alignCenter, false)
  fonts[fRight] = createTextFormat(dwF, "Segoe UI", 11, weightRegular, alignTrailing, false)
  true

proc releaseImages()

proc releaseTarget() =
  releaseImages()
  wingpu.releaseGpu(gpu)
  rt = nil
  br = nil

proc createTarget*(): bool =
  var rect: RECT
  GetClientRect(gHwnd, addr rect)
  pxW = max(1, rect.right)
  pxH = max(1, rect.bottom)
  if not wingpu.initGpu(gpu, gHwnd, pxW, pxH, [wingpu.rgbColor(0xFFFFFF)]): return false
  # the device context has the vtable of a render target: the d2d.nim drawing procs work on it unchanged
  rt = cast[Com](gpu.deviceContext)
  br = cast[Com](gpu.brushes[0])
  setDpi(rt, 96 * gScale)
  setTextAA(rt, 1)
  true

proc gfxResize*(w, h: int) =
  ## The client size in pixels.
  pxW = int32(w)
  pxH = int32(h)
  occluded = false

proc gfxResume*() = occluded = false

proc gfxSetDpi*() =
  if rt != nil: setDpi(rt, 96 * gScale)

proc frameOccluded*(): bool = occluded

proc setGlass*(enabled: bool): bool =
  ## Blur-behind on/off; true if the DWM accepted it.
  enableBlurBehind(gHwnd, enabled)

proc beginFrame*(background: Color): bool =
  if rt == nil and not createTarget(): return false
  if not wingpu.resizeGpu(gpu, pxW, pxH):
    releaseTarget()
    requestRedraw()
    return false
  setDpi(rt, 96 * gScale)
  inc frameNo
  if frameNo mod 120 == 0:                            # text layouts nobody drew for 120 frames are given back
    var old: seq[(string, FontId, int32, int32)]
    for k, v in layouts:
      if v[1] < frameNo - 120: old.add k
    for k in old:
      release(layouts[k][0])
      layouts.del k
  wingpu.beginFrame(gpu)
  clear(rt, toD(background))
  true

proc endFrame*(): bool =
  ## False: the device was lost or the target must be rebuilt; it is recreated by the next frame.
  let presentResult = wingpu.endDrawFrame(gpu)
  if presentResult < 0:
    releaseTarget()
    return false
  lap(6)                                              # ENTITYMESH_TRACE: the Direct2D flush apart from the vsync wait
  let pixelHeight = wingpu.presentFrame(gpu)                   # paced to the display
  occluded = pixelHeight == wingpu.Occluded
  if pixelHeight < 0:
    releaseTarget()
    return false
  true

proc fill*(r: Box, rad: float32, color: Color) =
  br.setColor(toD(color))
  if rad > 0: fillRound(rt, toR(r), rad, br) else: fillRect(rt, toR(r), br)

proc stroke*(r: Box, rad, width: float32, color: Color) =
  br.setColor(toD(color))
  strokeRound(rt, toR(r), rad, width, br)

proc fillCircle*(centerX, centerY, r: float32, color: Color) =
  br.setColor(toD(color))
  fillEllipse(rt, centerX, centerY, r, br)

proc strokeCircle*(centerX, centerY, r, width: float32, color: Color) =
  br.setColor(toD(color))
  strokeEllipse(rt, centerX, centerY, r, width, br)

proc line*(x0, y0, x1, y1, width: float32, color: Color) =
  br.setColor(toD(color))
  drawLine(rt, x0, y0, x1, y1, width, br)

proc lines*(pts: openArray[float32], width: float32, color: Color) =
  ## Many segments (x0, y0, x1, y1 each) of one width and colour.
  br.setColor(toD(color))
  for k in 0 ..< pts.len div 4: drawLine(rt, pts[4 * k], pts[4 * k + 1], pts[4 * k + 2], pts[4 * k + 3], width, br)

proc fillPolygon*(pts: openArray[float32], color: Color) =
  ## Closed polygon of x,y pairs.
  br.setColor(toD(color))
  d2d.fillPolygon(rt, pts, br)

proc drawText*(text: string, font: FontId, r: Box, color: Color) =
  ## A text is shaped once (IDWriteTextLayout) and drawn from the cache while it stays on screen: DrawText would let
  ## DirectWrite lay it out again on every call, about 50 us per label.
  if text.len == 0: return
  br.setColor(toD(color))
  let w = r.right - r.left
  let h = r.bottom - r.top
  if w <= 0 or h <= 0: return
  let key = (text, font, int32(w * 4), int32(h * 4))
  var lay: Com
  layouts.withValue(key, v):
    v[1] = frameNo
    lay = v[0]
  do:
    if layouts.len >= 8000:                           # a burst of one-off texts: start over
      for v in layouts.values: release(v[0])
      layouts.clear()
    lay = createTextLayout(dwF, text, fonts[font], float32(key[2]) / 4, float32(key[3]) / 4)
    if lay == nil:
      d2d.drawText(rt, text, fonts[font], toR(r), br)
      return
    layouts[key] = (lay, frameNo)
  drawTextLayout(rt, r.left, r.top, lay, br)

# ---- lead images: Windows Imaging Component decodes the cached file, a Direct2D bitmap brush paints it (rounded) --------
const ImagesSupported* = true
const MaxImages = 24

type
  ImgEntry = object
    bmp, brush: Com
    cropX, cropY: float32            ## DIPs of the scaled picture that lie outside the box (centre crop)
  WicSizeU = object
    w, h: uint32
  WicBitmapProps = object
    format, alphaMode: uint32
    dpiX, dpiY: float32
  WicBrushProps = object
    extendX, extendY, interp: uint32

var images: Table[string, ImgEntry]

proc comInit(reserved: pointer, coInit: uint32): HRESULT {.stdcall, dynlib: "ole32.dll", importc: "CoInitializeEx".}
proc comCreate(clsid: ptr GUID, outer: pointer, ctx: uint32, iid: ptr GUID, o: ptr Com): HRESULT
  {.stdcall, dynlib: "ole32.dll", importc: "CoCreateInstance".}

proc releaseImages() =
  for entry in images.values:
    release(entry.brush); release(entry.bmp)
  images.clear()

proc imageHas*(key: string): bool = key in images

proc decodeFile(path: string, pixelWidth, pixelHeight: int): tuple[w, h: int, px: seq[byte]] =
  ## Decodes and scales (Fant) so that the picture covers pw x ph pixels, as premultiplied BGRA; w == 0 on any failure.
  discard comInit(nil, 2'u32)
  var factory, decoder, frame, scaler, conv: Com
  defer:
    release(conv); release(scaler); release(frame); release(decoder); release(factory)
  var clsid = GUID(Data1: 0xcacaf262'i32, Data2: 0x9370, Data3: 0x4615, Data4: [0xa1'u8, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a])
  var iid = GUID(Data1: 0xec5ec8a9'i32, Data2: 0xc395, Data3: 0x4314, Data4: [0x9c'u8, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70])
  var fmt = GUID(Data1: 0x6fddc324'i32, Data2: 0x4e03, Data3: 0x4bfe, Data4: [0xb1'u8, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10])
  if comCreate(addr clsid, nil, 1'u32, addr iid, addr factory) < 0: return
  let wide = newWideCString(path)
  # IWICImagingFactory::CreateDecoderFromFilename (3): GENERIC_READ, metadata on demand
  if cast[proc(s: Com, f: pointer, v: pointer, acc: uint32, opt: uint32, o: ptr Com): HRESULT {.stdcall.}](factory.vtbl[3])(
      factory, cast[pointer](addr wide[0]), nil, 0x80000000'u32, 0, addr decoder) < 0: return
  # IWICBitmapDecoder::GetFrame (13)
  if cast[proc(s: Com, i: uint32, o: ptr Com): HRESULT {.stdcall.}](decoder.vtbl[13])(decoder, 0, addr frame) < 0: return
  var sourceWidth, sourceHeight: uint32
  # IWICBitmapSource::GetSize (3)
  if cast[proc(s: Com, w, h: ptr uint32): HRESULT {.stdcall.}](frame.vtbl[3])(frame, addr sourceWidth, addr sourceHeight) < 0 or sourceWidth == 0 or sourceHeight == 0: return
  let scale = max(pixelWidth.float / sourceWidth.float, pixelHeight.float / sourceHeight.float)
  let decodedWidth = max(int(ceil(sourceWidth.float * scale)), pixelWidth)
  let decodedHeight = max(int(ceil(sourceHeight.float * scale)), pixelHeight)
  # IWICImagingFactory::CreateBitmapScaler (11), IWICBitmapScaler::Initialize (8; 3 = Fant)
  if cast[proc(s: Com, o: ptr Com): HRESULT {.stdcall.}](factory.vtbl[11])(factory, addr scaler) < 0: return
  if cast[proc(s: Com, src: Com, w, h: uint32, mode: uint32): HRESULT {.stdcall.}](scaler.vtbl[8])(
      scaler, frame, decodedWidth.uint32, decodedHeight.uint32, 3) < 0: return
  # IWICImagingFactory::CreateFormatConverter (10), IWICFormatConverter::Initialize (8)
  if cast[proc(s: Com, o: ptr Com): HRESULT {.stdcall.}](factory.vtbl[10])(factory, addr conv) < 0: return
  if cast[proc(s: Com, src: Com, f: ptr GUID, dither: uint32, pal: pointer, alpha: float64, ptype: uint32): HRESULT {.stdcall.}](
      conv.vtbl[8])(conv, scaler, addr fmt, 0, nil, 0.0, 0) < 0: return
  var pixels = newSeq[byte](decodedWidth * decodedHeight * 4)
  # IWICBitmapSource::CopyPixels (7)
  if cast[proc(s: Com, r: pointer, stride, size: uint32, buf: pointer): HRESULT {.stdcall.}](conv.vtbl[7])(
      conv, nil, (decodedWidth * 4).uint32, pixels.len.uint32, addr pixels[0]) < 0: return
  (decodedWidth, decodedHeight, pixels)

proc imageLoad*(key, path: string, boxW, boxH: float32): bool =
  ## Decodes the file for a box of boxW x boxH DIPs and uploads it. False when the file is no picture.
  if rt == nil: return false
  if images.len >= MaxImages:
    var drop = ""
    for k in images.keys:
      drop = k
      break
    release(images[drop].brush); release(images[drop].bmp)
    images.del(drop)
  let pixelWidth = max(1, int(boxW * gScale + 0.5))
  let pixelHeight = max(1, int(boxH * gScale + 0.5))
  let decoded = decodeFile(path, pixelWidth, pixelHeight)
  if decoded.w == 0: return false
  var props = WicBitmapProps(format: 87, alphaMode: 1, dpiX: 96 * gScale, dpiY: 96 * gScale)   # one pixel = 1 / gScale DIP
  var entry: ImgEntry
  # ID2D1RenderTarget::CreateBitmap (4)
  if cast[proc(s: Com, size: WicSizeU, data: pointer, pitch: uint32, p: ptr WicBitmapProps, o: ptr Com): HRESULT {.stdcall.}](
      rt.vtbl[4])(rt, WicSizeU(w: decoded.w.uint32, h: decoded.h.uint32), unsafeAddr decoded.px[0], (decoded.w * 4).uint32, addr props, addr entry.bmp) < 0: return false
  var brushProps = WicBrushProps(extendX: 0, extendY: 0, interp: 1)
  # ID2D1RenderTarget::CreateBitmapBrush (7)
  if cast[proc(s: Com, bmp: Com, p: ptr WicBrushProps, bp2: pointer, o: ptr Com): HRESULT {.stdcall.}](rt.vtbl[7])(
      rt, entry.bmp, addr brushProps, nil, addr entry.brush) < 0:
    release(entry.bmp)
    return false
  entry.cropX = float32(decoded.w - pixelWidth) / 2 / gScale
  entry.cropY = float32(decoded.h - pixelHeight) / 2 / gScale
  images[key] = entry
  true

proc imageDraw*(key: string, x, y, w, h, rad, alpha: float32) =
  ## The picture centre-cropped into the rounded box (x, y, w, h).
  if key notin images: return
  let entry = images[key]
  setBrushOpacity(entry.brush, alpha)
  setTransform(rt, x - entry.cropX, y - entry.cropY)               # the brush starts at the origin of the transformed space
  fillRound(rt, D2DRect(left: entry.cropX, top: entry.cropY, right: entry.cropX + w, bottom: entry.cropY + h), rad, entry.brush)
  setTransform(rt, 0, 0)
