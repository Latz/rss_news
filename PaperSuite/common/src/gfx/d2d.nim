## Direct2D on a plain window: ID2D1HwndRenderTarget (an ID2D1RenderTarget), no D3D swap chain needed for a
## drawer that repaints only on input. Drawing units are DIPs: the target carries the window's DPI.
##
## vtable indices (0-based, IUnknown = 0..2, ID2D1Resource::GetFactory = 3):
##   ID2D1Factory:      CreateHwndRenderTarget = 14
##   ID2D1RenderTarget: CreateSolidColorBrush = 8, DrawRectangle = 16, FillRectangle = 17,
##                      FillRoundedRectangle = 19, DrawText = 27, DrawTextLayout = 28, Clear = 47,
##                      BeginDraw = 48, EndDraw = 49, PushAxisAlignedClip = 45, PopAxisAlignedClip = 46
##   ID2D1HwndRenderTarget: Resize = 58
##   ID2D1SolidColorBrush: SetColor = 8
import std/widestrs
import com, dwrite

type
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    left*, top*, right*, bottom*: float32
  Point2F* = object
    x*, y*: float32
  RoundedRectF = object
    rect: RectF
    radiusX, radiusY: float32
  PixelFormat = object
    format, alphaMode: uint32
  RenderTargetProps = object
    kind: uint32
    pixelFormat: PixelFormat
    dpiX, dpiY: float32
    usage, minLevel: uint32
  HwndRenderTargetProps = object
    hwnd: pointer
    width, height: uint32
    presentOptions: uint32

  Canvas* = ref object
    hwnd: pointer
    factory: Com
    rt: Com
    brush: Com
    dpi: float32
    widthPx, heightPx: int
    ready*: bool

const
  IidFactory = guid(0x06152247'u32, 0x6f50, 0x465a,
    [0x92'u8, 0x45, 0x11, 0x8b, 0xfd, 0x3b, 0x60, 0x07])
  PresentRetainContents = 0'u32

proc d2d1CreateFactory(kind: uint32, iid: ptr ComGuid, options: pointer, factory: ptr Com): int32
  {.stdcall, dynlib: "d2d1.dll", importc: "D2D1CreateFactory".}

type
  CreateHwndRtProc = proc(self: Com, props: ptr RenderTargetProps, hprops: ptr HwndRenderTargetProps,
    rt: ptr Com): int32 {.stdcall.}
  CreateBrushProc = proc(self: Com, color: ptr ColorF, props: pointer, brush: ptr Com): int32 {.stdcall.}
  FillRectProc = proc(self: Com, rect: ptr RectF, brush: Com) {.stdcall.}
  FillRoundedProc = proc(self: Com, rr: ptr RoundedRectF, brush: Com) {.stdcall.}
  DrawRectProc = proc(self: Com, rect: ptr RectF, brush: Com, width: float32, style: pointer) {.stdcall.}
  DrawTextProc = proc(self: Com, text: ptr uint16, length: uint32, format: Com, rect: ptr RectF, brush: Com,
    options, measuring: uint32) {.stdcall.}
  DrawLayoutProc = proc(self: Com, origin: Point2F, layout: Com, brush: Com, options: uint32) {.stdcall.}
  ClearProc = proc(self: Com, color: ptr ColorF) {.stdcall.}
  BeginDrawProc = proc(self: Com) {.stdcall.}
  EndDrawProc = proc(self: Com, tag1, tag2: pointer): int32 {.stdcall.}
  PushClipProc = proc(self: Com, rect: ptr RectF, mode: uint32) {.stdcall.}
  PopClipProc = proc(self: Com) {.stdcall.}
  ResizeProc = proc(self: Com, size: ptr array[2, uint32]): int32 {.stdcall.}
  SetColorProc = proc(self: Com, color: ptr ColorF) {.stdcall.}

func rgba*(red, green, blue: float32, alpha: float32 = 1.0): ColorF = ColorF(r: red, g: green, b: blue, a: alpha)

func rgb8*(hex: uint32, alpha: float32 = 1.0): ColorF =
  ## 0xRRGGBB -> ColorF.
  ColorF(r: float32((hex shr 16) and 0xFF) / 255, g: float32((hex shr 8) and 0xFF) / 255,
         b: float32(hex and 0xFF) / 255, a: alpha)

func rect*(left, top, right, bottom: float32): RectF = RectF(left: left, top: top, right: right, bottom: bottom)

proc createTarget(canvas: Canvas) =
  var props = RenderTargetProps(dpiX: canvas.dpi, dpiY: canvas.dpi)
  var targetProps = HwndRenderTargetProps(hwnd: canvas.hwnd, width: uint32(max(canvas.widthPx, 1)), height: uint32(max(canvas.heightPx, 1)),
                                 presentOptions: PresentRetainContents)
  check(cast[CreateHwndRtProc](canvas.factory.vtbl[14])(canvas.factory, addr props, addr targetProps, addr canvas.rt),
        "CreateHwndRenderTarget")
  var white = rgba(1, 1, 1)
  check(cast[CreateBrushProc](canvas.rt.vtbl[8])(canvas.rt, addr white, nil, addr canvas.brush), "CreateSolidColorBrush")
  canvas.ready = true

proc newCanvas*(hwnd: pointer, widthPx, heightPx: int, dpi: float32): Canvas =
  result = Canvas(hwnd: hwnd, widthPx: widthPx, heightPx: heightPx, dpi: dpi)
  var iid = IidFactory
  check(d2d1CreateFactory(0, addr iid, nil, addr result.factory), "D2D1CreateFactory")
  try:
    createTarget(result)
  except GfxError:
    comRelease(result.factory)
    raise

proc releaseTarget(canvas: Canvas) =
  canvas.ready = false
  comRelease(canvas.brush)
  comRelease(canvas.rt)

proc destroy*(canvas: Canvas) =
  releaseTarget(canvas)
  comRelease(canvas.factory)

proc recreate*(canvas: Canvas) =
  ## After D2DERR_RECREATE_TARGET (display change, remote session switch): rebuild the target.
  releaseTarget(canvas)
  createTarget(canvas)

proc resize*(canvas: Canvas, widthPx, heightPx: int, dpi: float32) =
  canvas.widthPx = widthPx
  canvas.heightPx = heightPx
  if dpi != canvas.dpi:
    canvas.dpi = dpi
    recreate(canvas)                    # the DPI is part of the target properties
  elif canvas.ready:
    var size = [uint32(max(widthPx, 1)), uint32(max(heightPx, 1))]
    check(cast[ResizeProc](canvas.rt.vtbl[58])(canvas.rt, addr size), "Resize")

func widthDip*(canvas: Canvas): float32 = canvas.widthPx.float32 * 96'f32 / canvas.dpi
func heightDip*(canvas: Canvas): float32 = canvas.heightPx.float32 * 96'f32 / canvas.dpi

proc beginDraw*(canvas: Canvas) = cast[BeginDrawProc](canvas.rt.vtbl[48])(canvas.rt)

proc endDraw*(canvas: Canvas): int32 =
  ## 0 or a HRESULT; `RecreateTarget` means: call `recreate` and draw again.
  cast[EndDrawProc](canvas.rt.vtbl[49])(canvas.rt, nil, nil)

proc clear*(canvas: Canvas, col: ColorF) =
  var color = col
  cast[ClearProc](canvas.rt.vtbl[47])(canvas.rt, addr color)

proc setColor(canvas: Canvas, col: ColorF) =
  var color = col
  cast[SetColorProc](canvas.brush.vtbl[8])(canvas.brush, addr color)

proc fillRect*(canvas: Canvas, rect: RectF, col: ColorF) =
  canvas.setColor(col)
  var roundedRect = rect
  cast[FillRectProc](canvas.rt.vtbl[17])(canvas.rt, addr roundedRect, canvas.brush)

proc fillRound*(canvas: Canvas, rect: RectF, radius: float32, col: ColorF) =
  canvas.setColor(col)
  var roundedRect = RoundedRectF(rect: rect, radiusX: radius, radiusY: radius)
  cast[FillRoundedProc](canvas.rt.vtbl[19])(canvas.rt, addr roundedRect, canvas.brush)

proc strokeRect*(canvas: Canvas, rect: RectF, width: float32, col: ColorF) =
  canvas.setColor(col)
  var roundedRect = rect
  cast[DrawRectProc](canvas.rt.vtbl[16])(canvas.rt, addr roundedRect, canvas.brush, width, nil)

proc drawText*(canvas: Canvas, text: string, format: Com, rect: RectF, col: ColorF, clip = false) =
  ## `clip` = D2D1_DRAW_TEXT_OPTIONS_CLIP: text is cut at the rectangle (grid cells).
  if text.len == 0: return
  canvas.setColor(col)
  let w = newWideCString(text)
  var roundedRect = rect
  cast[DrawTextProc](canvas.rt.vtbl[27])(canvas.rt, wptr(w), wlen(w).uint32, format, addr roundedRect, canvas.brush,
    if clip: 2 else: 0, 0)

proc drawLayout*(canvas: Canvas, x, y: float32, layout: Com, col: ColorF) =
  canvas.setColor(col)
  cast[DrawLayoutProc](canvas.rt.vtbl[28])(canvas.rt, Point2F(x: x, y: y), layout, canvas.brush, 0)

proc pushClip*(canvas: Canvas, rect: RectF) =
  var roundedRect = rect
  cast[PushClipProc](canvas.rt.vtbl[45])(canvas.rt, addr roundedRect, 1)

proc popClip*(canvas: Canvas) = cast[PopClipProc](canvas.rt.vtbl[46])(canvas.rt)
