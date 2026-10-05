## The Direct2D drawing layer of Newsboard: the shared COM bindings (wingpu), the brush roles of
## this app and the WIC image decoding.

import winim/lean
from std/math import ceil
import wingpu
export wingpu

type
  Brush* = enum
    ## Every solid-colour brush the window draws with, recreated whenever the
    ## colour palette (light/dark theme) changes; see `setBrushColors`. The
    ## order is the order of the colours passed to initGpu (palette.brushColors).
    brNew,       ## a headline marked as new/unread
    brOld,       ## a headline older than the "fresh" cutoff (faded)
    brNormal,    ## a regular (not new, not old, not highlighted) headline
    brAccent,    ## the window's border accent stripe
    brHamBg,     ## background of the hamburger-menu icon button
    brHamIcon,   ## the hamburger icon's bars
    brLoad,      ## the "loading..." placeholder text shown before any feed data arrives
    brHighlight, ## a headline matching one of the user's highlight keywords
    ## newsboard glass look (all carry an alpha channel):
    brTint,       ## window surface, translucent so the blur shows through
    brGlass,      ## card / pill fill
    brGlassHover, ## hovered card / pill fill
    brGlassBorder, ## 1px rim of cards and of the window
    brSpecular,   ## light edge along the top of a card
    brShadow,     ## soft drop shadow layer under cards
    brAccentSoft, ## translucent accent: the active tab pill
    brSkeleton,   ## placeholder bars while the first feeds load (stacked 1..4 times for the shimmer)
    brIconDim,    ## resting settings icon: the muted text colour, dimmed further
    brPanel       ## nearly opaque window colour: tooltips stay readable however transparent the window is

proc `[]`*(brushes: seq[ComP], role: Brush): ComP =
  ## `gpu.brushes[brNew]`: the brush of a role.
  brushes[ord role]

# ── images: WIC decoding + a D2D bitmap brush ────────────────────────────────
## An article image is decoded with the Windows Imaging Component (JPEG/PNG/GIF/BMP, no extra
## dependency), scaled so it covers the target box, and kept as premultiplied BGRA pixels.
## Drawing uses an ID2D1BitmapBrush so the picture gets rounded corners through the ordinary
## `fillRoundedRect`. Vtable slots checked with offsetof against d2d1.h / wincodec.h.

type
  SizeU = object
    ## D2D1_SIZE_U
    width, height: uint32

  BitmapProps = object
    ## D2D1_BITMAP_PROPERTIES (D2D1_PIXEL_FORMAT + dpi)
    format: uint32       ## DXGI_FORMAT (87 = B8G8R8A8_UNORM)
    alphaMode: uint32    ## D2D1_ALPHA_MODE (1 = PREMULTIPLIED)
    dpiX, dpiY: float32

  BitmapBrushProps = object
    ## D2D1_BITMAP_BRUSH_PROPERTIES
    extendModeX, extendModeY: uint32   ## D2D1_EXTEND_MODE (0 = CLAMP)
    interpolationMode: uint32          ## D2D1_BITMAP_INTERPOLATION_MODE (1 = LINEAR)

  Matrix3x2 = object
    ## D2D1_MATRIX_3X2_F
    m11, m12, m21, m22, dx, dy: float32

  DecodedImage* = object
    width*, height*: int32   ## 0 = nothing decoded
    pixels*: seq[byte]       ## premultiplied BGRA, width * height * 4 bytes

let
  ClsidWicImagingFactory = ComGuid(data1: 0xcacaf262'u32, data2: 0x9370, data3: 0x4615,
    data4: [0xa1'u8, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a])          ## CLSID_WICImagingFactory
  IidWicImagingFactory = ComGuid(data1: 0xec5ec8a9'u32, data2: 0xc395, data3: 0x4314,
    data4: [0x9c'u8, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70])          ## IID_IWICImagingFactory
  GuidWicPixelFormat32bppPBGRA = ComGuid(data1: 0x6fddc324'u32, data2: 0x4e03, data3: 0x4bfe,
    data4: [0xb1'u8, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10])          ## GUID_WICPixelFormat32bppPBGRA

proc comInitializeEx(reserved: pointer, coInit: uint32): Hr {.stdcall, dynlib: "ole32.dll", importc: "CoInitializeEx".}
proc comCreateInstance(clsid: ptr ComGuid, outer: pointer, clsContext: uint32, iid: ptr ComGuid,
                       outObj: ptr ComP): Hr {.stdcall, dynlib: "ole32.dll", importc: "CoCreateInstance".}

proc decodeImageFile*(path: string, boxWidth, boxHeight: int32): DecodedImage =
  ## Decodes the image file and scales it (Fant filter, aspect kept) just far enough to cover
  ## boxWidth x boxHeight; the caller crops the overflow. width == 0 on any failure. Never raises.
  discard comInitializeEx(nil, 2'u32)   # COINIT_APARTMENTTHREADED; "already initialised" results are fine
  var factory, decoder, frame, scaler, formatConverter: ComP
  defer:
    release(formatConverter); release(scaler); release(frame); release(decoder); release(factory)
  var clsid = ClsidWicImagingFactory
  var iid = IidWicImagingFactory
  if comCreateInstance(addr clsid, nil, 1'u32, addr iid, addr factory) < 0: return   # CLSCTX_INPROC_SERVER
  let widePath = newWideCString(path)
  # IWICImagingFactory::CreateDecoderFromFilename (slot 3): GENERIC_READ, metadata on demand
  if slot(factory, 3, proc(self: ComP, filename: pointer, vendor: pointer, access: uint32, options: uint32,
      outDecoder: ptr ComP): Hr {.stdcall.})(factory, cast[pointer](addr widePath[0]), nil, 0x80000000'u32, 0,
      addr decoder) < 0: return
  # IWICBitmapDecoder::GetFrame (slot 13): first frame (GIF: first picture)
  if slot(decoder, 13, proc(self: ComP, index: uint32, outFrame: ptr ComP): Hr {.stdcall.})(
      decoder, 0, addr frame) < 0: return
  var sourceWidth, sourceHeight: uint32
  # IWICBitmapSource::GetSize (slot 3)
  if slot(frame, 3, proc(self: ComP, width, height: ptr uint32): Hr {.stdcall.})(
      frame, addr sourceWidth, addr sourceHeight) < 0 or sourceWidth == 0 or sourceHeight == 0: return
  let scale = max(boxWidth.float / sourceWidth.float, boxHeight.float / sourceHeight.float)
  let scaledWidth = max(int32(ceil(sourceWidth.float * scale)), boxWidth)
  let scaledHeight = max(int32(ceil(sourceHeight.float * scale)), boxHeight)
  # IWICImagingFactory::CreateBitmapScaler (slot 11), IWICBitmapScaler::Initialize (slot 8; 3 = Fant)
  if slot(factory, 11, proc(self: ComP, outScaler: ptr ComP): Hr {.stdcall.})(factory, addr scaler) < 0: return
  if slot(scaler, 8, proc(self: ComP, source: ComP, width, height: uint32, mode: uint32): Hr {.stdcall.})(
      scaler, frame, scaledWidth.uint32, scaledHeight.uint32, 3) < 0: return
  # IWICImagingFactory::CreateFormatConverter (slot 10), IWICFormatConverter::Initialize (slot 8):
  # to premultiplied BGRA, no dithering, no palette
  if slot(factory, 10, proc(self: ComP, outFormatConverter: ptr ComP): Hr {.stdcall.})(factory, addr formatConverter) < 0: return
  var pixelFormat = GuidWicPixelFormat32bppPBGRA
  if slot(formatConverter, 8, proc(self: ComP, source: ComP, format: ptr ComGuid, dither: uint32, palette: pointer,
      alphaThresholdPercent: float64, paletteType: uint32): Hr {.stdcall.})(
      formatConverter, scaler, addr pixelFormat, 0, nil, 0.0, 0) < 0: return
  var pixels = newSeq[byte](scaledWidth * scaledHeight * 4)
  # IWICBitmapSource::CopyPixels (slot 7): whole bitmap
  if slot(formatConverter, 7, proc(self: ComP, rect: pointer, stride, bufferSize: uint32,
      buffer: pointer): Hr {.stdcall.})(formatConverter, nil, (scaledWidth * 4).uint32, pixels.len.uint32,
      addr pixels[0]) < 0: return
  DecodedImage(width: scaledWidth, height: scaledHeight, pixels: pixels)

proc createImageBrush*(deviceContext: ComP, image: DecodedImage, outBitmap, outBrush: ptr ComP): bool =
  ## Uploads the pixels as a D2D bitmap and wraps it in a bitmap brush (clamped edges, linear
  ## filtering). Both objects belong to this device context: release them when the GPU is released.
  var bitmapProps = BitmapProps(format: 87, alphaMode: 1, dpiX: 96, dpiY: 96)
  # ID2D1RenderTarget::CreateBitmap (slot 4)
  if image.width <= 0 or image.pixels.len == 0 or
     slot(deviceContext, 4, proc(self: ComP, size: SizeU, srcData: pointer, pitch: uint32,
         props: ptr BitmapProps, outBitmap: ptr ComP): Hr {.stdcall.})(
         deviceContext, SizeU(width: image.width.uint32, height: image.height.uint32),
         unsafeAddr image.pixels[0], (image.width * 4).uint32, addr bitmapProps, outBitmap) < 0:
    return false
  var brushProps = BitmapBrushProps(extendModeX: 0, extendModeY: 0, interpolationMode: 1)
  # ID2D1RenderTarget::CreateBitmapBrush (slot 7); brush properties nil = opacity 1, identity transform
  if slot(deviceContext, 7, proc(self: ComP, bitmap: ComP, bitmapBrushProps: ptr BitmapBrushProps,
      brushProps: pointer, outBrush: ptr ComP): Hr {.stdcall.})(
      deviceContext, outBitmap[], addr brushProps, nil, outBrush) < 0:
    release(outBitmap[])
    return false
  true

proc setBrushOffset*(brush: ComP, offsetX, offsetY: float32) =
  ## ID2D1Brush::SetTransform (slot 5) with a pure translation: where the bitmap's top-left
  ## corner lands in device-context coordinates.
  var transform = Matrix3x2(m11: 1, m22: 1, dx: offsetX, dy: offsetY)
  slot(brush, 5, proc(self: ComP, transform: ptr Matrix3x2) {.stdcall.})(brush, addr transform)
