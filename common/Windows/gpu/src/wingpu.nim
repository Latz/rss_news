## Direct2D / DirectWrite / DirectComposition plumbing (hand-written COM
## vtable bindings -- winim has none for these). Vtable slot numbers were
## checked against the mingw-w64 headers (offsetof on the *Vtbl structs;
## dcomp.h by reading), because a wrong index is silent memory corruption.
## Every `slot(...)` call below is commented with the interface::method it
## invokes, so the index can be re-verified against the headers if needed.
##
## Ownership: `Gpu` and everything in it belongs to the render thread only.
## The DirectWrite factory/formats/layouts are free-threaded and shared.

import winim/lean
from std/sequtils import allIt
from std/strutils import fromHex, replace

type
  ComObj* = object
    ## The common header every COM interface starts with: a pointer to its
    ## vtable (array of method pointers). We never model the interface-specific
    ## fields after it -- everything is reached through `vtbl` and `slot`.
    vtbl*: ptr UncheckedArray[pointer]   ## the interface's vtable (array of method function pointers)
  ComP* = ptr ComObj                     ## a COM interface pointer (`nil` means "not created" / "released")
  Hr* = int32                            ## HRESULT: negative = failure, >= 0 = success (0 = S_OK)

  ComGuid* = object
    ## Binary layout of a Win32 GUID (16 bytes total), used to identify which
    ## COM interface to fetch from QueryInterface or to create.
    data1*: uint32          ## first 4 bytes
    data2*, data3*: uint16  ## next 2 + 2 bytes
    data4*: array[8, uint8] ## last 8 bytes, taken verbatim from the header's byte list

  Pt2F = object
    ## D2D1_POINT_2F -- a 2D point in DIPs (device-independent pixels, 1 DIP = 1/96 inch).
    x, y: float32           ## horizontal / vertical position, in DIPs

  ColorF* = object
    ## D2D1_COLOR_F -- a colour as four 0.0..1.0 float channels (not 0..255 bytes).
    r*, g*, b*, a*: float32 ## red / green / blue / alpha (1.0 = fully opaque)

  RectF* = object
    ## D2D1_RECT_F -- an axis-aligned rectangle in DIPs, given by its edges
    ## (not by an origin + size).
    left*, top*, right*, bottom*: float32 ## edge positions, in DIPs

  RoundedRectF = object
    ## D2D1_ROUNDED_RECT -- a rectangle (edges) with one corner radius per axis.
    rect: RectF
    radiusX, radiusY: float32

  EllipseF = object
    ## D2D1_ELLIPSE -- an ellipse given by its centre point and the two radii.
    centerX, centerY: float32  ## centre position, in DIPs
    radiusX, radiusY: float32  ## horizontal / vertical radius, in DIPs

  CreationProps = object
    ## D2D1_CREATION_PROPERTIES, passed to D2D1CreateDevice. We always pass
    ## this zeroed (see `initGpu`), which selects the defaults described below.
    threadingMode: uint32 ## D2D1_THREADING_MODE (0 = single-threaded, what we use)
    debugLevel: uint32    ## D2D1_DEBUG_LEVEL (0 = none, no debug layer)
    options: uint32       ## D2D1_DEVICE_CONTEXT_OPTIONS bitmask (0 = none)

  SwapDesc = object
    ## DXGI_SWAP_CHAIN_DESC1, describing the swapchain to create.
    width, height: uint32     ## back-buffer size, in pixels
    format: uint32             ## DXGI_FORMAT of the back buffer (we use 87 = B8G8R8A8_UNORM)
    stereo: int32               ## DXGI_BOOL: stereo (3D) swapchain; we always pass 0 (false)
    sampleCount: uint32       ## MSAA sample count; 1 = no multisampling
    sampleQuality: uint32     ## MSAA quality level; 0 when sampleCount is 1
    bufferUsage: uint32       ## DXGI_USAGE bitmask (we use 0x20 = RENDER_TARGET_OUTPUT)
    bufferCount: uint32       ## number of back buffers (we use 2, i.e. double-buffered)
    scaling: uint32             ## DXGI_SCALING if the window size differs from the buffer (0 = STRETCH)
    swapEffect: uint32         ## DXGI_SWAP_EFFECT (we use 3 = FLIP_SEQUENTIAL)
    alphaMode: uint32         ## DXGI_ALPHA_MODE (we use 1 = PREMULTIPLIED, required for composition)
    flags: uint32               ## DXGI_SWAP_CHAIN_FLAG bitmask (we set the frame-latency-waitable flag)

  BitmapProps1 = object
    ## D2D1_BITMAP_PROPERTIES1, describing the D2D bitmap wrapped around the
    ## swapchain's back-buffer surface in `bindTarget`.
    format: uint32          ## DXGI_FORMAT of the bitmap (matches the swapchain's format, 87)
    alphaMode: uint32       ## D2D1_ALPHA_MODE (1 = PREMULTIPLIED)
    dpiX, dpiY: float32     ## bitmap DPI; we always use 96 (i.e. 1 DIP = 1 pixel)
    options: uint32         ## D2D1_BITMAP_OPTIONS bitmask (3 = TARGET | CANNOT_DRAW: usable as a
                             ## render target, but not as a source for D2D drawing operations)
    colorContext: pointer   ## optional ID2D1ColorContext*; nil = use the default colour space

  TextMetrics* = object
    ## DWRITE_TEXT_METRICS, the measured size/shape of a laid-out text block.
    left*, top*: float32                       ## offset of the text's bounding box from the layout origin
    width*: float32                             ## width of the formatted text, ignoring trailing whitespace
    widthIncludingTrailingWhitespace*: float32  ## width including any trailing whitespace on the line
    height*: float32                             ## height of the formatted text
    layoutWidth*, layoutHeight*: float32       ## the maxWidth/maxHeight the layout was created with
    maxBidiReorderingDepth*: uint32             ## deepest bidirectional (RTL/LTR) nesting level used
    lineCount*: uint32                           ## number of text lines

  LineMetrics = object
    ## DWRITE_LINE_METRICS
    length, trailingWhitespaceLength, newlineLength: uint32
    height, baseline: float32
    isTrimmed: int32

  Gpu* = object
    ## All GPU/COM state for one ticker window. Zero-value (`Gpu()`) means
    ## "not initialized yet"; `deviceContext == nil` is the standard check for that.
    d3dDevice: ComP        ## ID3D11Device -- the Direct3D 11 device
    dxgiDevice: ComP       ## IDXGIDevice -- `d3dDevice`, queried for its DXGI interface
    d2dDevice: ComP        ## ID2D1Device -- the Direct2D device built on top of `dxgiDevice`
    swapChain: ComP        ## IDXGISwapChain1 -- the DXGI swapchain feeding the composition visual
    targetBitmap: ComP     ## ID2D1Bitmap1 -- D2D bitmap wrapping the swapchain's current back buffer
    deviceContext*: ComP   ## ID2D1DeviceContext -- issues every draw call (fillRect, drawLayout, ...)
    dcompDevice: ComP      ## IDCompositionDevice -- the DirectComposition device for this window
    dcompTarget: ComP      ## IDCompositionTarget -- binds the composition tree to `hwnd`
    dcompVisual: ComP      ## IDCompositionVisual -- the single visual displaying `swapChain`
    brushes*: seq[ComP]   ## one ID2D1SolidColorBrush per colour given to `initGpu`/`setBrushColors`, in that order
                           ## (an app indexes them through its own enum, see wingpu README)
    themeGen*: int          ## palette "generation" counter the brushes were last built for
                             ## (compared against TickerState.palette generation to know when to rebuild)
    frameWaitHandle: HANDLE ## signalled by DXGI when the swapchain can accept another frame;
                             ## 0 if the swapchain doesn't support frame-latency waiting
    width*, height*: int32  ## current back-buffer size in pixels (as last passed to initGpu/resizeGpu)

const
  FrameLatencyFlag = 0x40'u32    ## DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT:
                                  ## lets us fetch a waitable handle for frame pacing (see `waitFrame`)
  DeviceRemoved* = 0x887A0005'i32  ## DXGI_ERROR_DEVICE_REMOVED: GPU driver reset/crashed/unplugged
  DeviceReset*   = 0x887A0007'i32  ## DXGI_ERROR_DEVICE_RESET: GPU device was reset
  RecreateTarget* = 0x8899000C'i32 ## D2DERR_RECREATE_TARGET: the D2D target must be rebuilt
  Occluded*      = Hr(0x087A0001)             ## DXGI_STATUS_OCCLUDED: window fully hidden, Present() was a no-op

func guid(text: string): ComGuid {.compileTime.} =
  ## A GUID as the headers and the registry write it.
  let hex = text.replace("-", "")
  doAssert hex.len == 32, "not a GUID: " & text
  result = ComGuid(data1: fromHex[uint32](hex[0 .. 7]), data2: fromHex[uint16](hex[8 .. 11]),
                   data3: fromHex[uint16](hex[12 .. 15]))
  for index, part in result.data4.mpairs: part = fromHex[uint8](hex[16 + 2 * index .. 17 + 2 * index])

let
  ## Interface IDs (IIDs), used with QueryInterface / the *CreateDevice calls
  ## to say which COM interface we want back. Each one identifies exactly one
  ## interface; the names say which.
  IidDxgiDevice     = guid("54ec77fa-1377-44e6-8c32-88fd5f44c84c")  ## IID_IDXGIDevice
  IidDxgiFactory2   = guid("50c83a1c-e072-4c48-87b0-3630fa36a6d0")  ## IID_IDXGIFactory2
  IidDxgiSwapChain2 = guid("a8be2ac4-199f-4946-b331-79599fb98de7")  ## IID_IDXGISwapChain2
  IidDxgiSurface    = guid("cafcb56c-6ac3-4889-bf47-9e23bbd260ec")  ## IID_IDXGISurface
  IidDWriteFactory  = guid("b859ee5a-d838-4b5b-a2e8-1adc7d93db48")  ## IID_IDWriteFactory
  IidDCompDevice    = guid("c37ea93a-e7aa-450d-b16f-9746cb0407f3")  ## IID_IDCompositionDevice

proc D3D11CreateDevice(
    adapter: pointer,          # IDXGIAdapter* to use, or nil for the default adapter
    driverType: uint32,        # D3D_DRIVER_TYPE (1 = HARDWARE, 5 = WARP software rasterizer)
    software: pointer,         # HMODULE of a software rasterizer DLL; nil unless driverType = SOFTWARE
    flags: uint32,             # D3D11_CREATE_DEVICE_* bitmask (we pass BGRA_SUPPORT for D2D interop)
    featureLevels: pointer,    # caller-supplied D3D_FEATURE_LEVEL array, or nil to let D3D choose
    numFeatureLevels: uint32,  # length of `featureLevels`; 0 when `featureLevels` is nil
    sdkVersion: uint32,        # always D3D11_SDK_VERSION (7)
    outDevice: ptr ComP,       # out: the created ID3D11Device
    outFeatureLevel: pointer,  # out: D3D_FEATURE_LEVEL* actually selected, or nil if not needed
    outContext: pointer        # out: ID3D11DeviceContext**, or nil if not needed
    ): Hr {.stdcall, dynlib: "d3d11.dll", importc.}

proc D2D1CreateDevice(
    dxgiDevice: ComP,             # the IDXGIDevice to build the D2D device on top of
    props: ptr CreationProps,     # creation properties (threading mode / debug level / options)
    outDevice: ptr ComP           # out: the created ID2D1Device
    ): Hr {.stdcall, dynlib: "d2d1.dll", importc.}

proc DWriteCreateFactory(
    factoryType: uint32,   # DWRITE_FACTORY_TYPE (0 = SHARED: cached, free-threaded, process-wide)
    iid: ptr ComGuid,          # IID of the factory interface to create (we pass IidDWriteFactory)
    outFactory: ptr ComP   # out: the created IDWriteFactory
    ): Hr {.stdcall, dynlib: "dwrite.dll", importc.}

proc DCompositionCreateDevice(
    dxgiDevice: ComP,     # the IDXGIDevice the composition device will render through
    iid: ptr ComGuid,         # IID of the device interface to create (we pass IidDCompDevice)
    outDevice: ptr ComP   # out: the created IDCompositionDevice
    ): Hr {.stdcall, dynlib: "dcomp.dll", importc.}

template slot*(obj: ComP, index: int, ProcType: typedesc): untyped =
  ## Reads vtable slot `index` off `obj` (a COM interface pointer) and casts
  ## it to a callable of type `ProcType`. The caller must then invoke the
  ## result with `obj` as the first ("this") argument, exactly like every COM
  ## method call does in C++.
  ##   obj      -- the COM interface pointer whose vtable to index into
  ##   index    -- zero-based vtable slot (method position in the interface)
  ##   ProcType -- a `proc(self: ComP, ...): T {.stdcall.}` type matching that method's signature
  ## Returns: the vtable entry, cast to `ProcType` (a callable function pointer).
  # nimqc:ignore(sink/cast) reason="COM vtable entries are untyped; ProcType is the method's signature"
  cast[ProcType](obj.vtbl[index])

proc release*(obj: var ComP) =
  ## IUnknown::Release (slot 2, universal for every COM interface). Decrements
  ## the object's reference count and sets `obj` to nil so it can't be used
  ## (or released) again. Safe to call on an already-nil `obj` (no-op).
  ##   obj -- (in/out) the interface pointer to release; set to nil afterwards
  ## No return value.
  if obj != nil:
    discard slot(obj, 2, proc(self: ComP): uint32 {.stdcall.})(obj)
    obj = nil

proc queryInterface(obj: ComP, iid: ComGuid, outObj: ptr ComP): Hr =
  ## IUnknown::QueryInterface (slot 0, universal for every COM interface).
  ## Asks `obj` for a pointer to one of the other COM interfaces it implements.
  ##   obj    -- the interface pointer to query
  ##   iid    -- the IID of the interface being requested
  ##   outObj -- out: the requested interface pointer, or nil on failure
  ## Returns: an Hr; negative means `obj` does not implement that interface.
  var iidCopy = iid
  slot(obj, 0, proc(self: ComP, iid: ptr ComGuid, outObj: ptr ComP): Hr {.stdcall.})(
    obj, addr iidCopy, outObj)

# ── DXGI ─────────────────────────────────────────────────────────────────────

proc present(swapChain: ComP, syncInterval, presentFlags: uint32): Hr =
  ## IDXGISwapChain::Present (slot 8). Hands the completed frame to DWM.
  ##   swapChain    -- the swapchain to present
  ##   syncInterval -- vblanks to wait for before presenting (we always pass 1)
  ##   presentFlags -- DXGI_PRESENT_* bitmask (we always pass 0)
  ## Returns: an Hr; also carries status codes like `Occluded` (not just errors).
  slot(swapChain, 8, proc(self: ComP, syncInterval, presentFlags: uint32): Hr {.stdcall.})(
    swapChain, syncInterval, presentFlags)

proc getBuffer(swapChain: ComP, bufferIndex: uint32, iid: ComGuid, outSurface: ptr ComP): Hr =
  ## IDXGISwapChain::GetBuffer (slot 9). Fetches one of the swapchain's back-buffer surfaces.
  ##   swapChain   -- the swapchain to fetch a buffer from
  ##   bufferIndex -- which back buffer (we always pass 0, the current one)
  ##   iid         -- IID of the surface interface wanted (we pass IidDxgiSurface)
  ##   outSurface  -- out: the requested IDXGISurface
  ## Returns: an Hr; negative on failure.
  var iidCopy = iid
  slot(swapChain, 9, proc(self: ComP, bufferIndex: uint32, iid: ptr ComGuid,
      outSurface: ptr ComP): Hr {.stdcall.})(swapChain, bufferIndex, addr iidCopy, outSurface)

proc resizeBuffers(swapChain: ComP, width, height: uint32): Hr =
  ## IDXGISwapChain::ResizeBuffers (slot 13). Recreates the back buffers at a
  ## new size; the caller must release every reference to the old buffers
  ## (`gpu.targetBitmap`) before calling this.
  ##   swapChain -- the swapchain to resize
  ##   width, height -- new back-buffer size, in pixels
  ## Returns: an Hr; negative on failure. Keeps the existing buffer count (0 =
  ## "don't change") and format (0 = "don't change"); FrameLatencyFlag is
  ## re-applied since ResizeBuffers replaces the whole flags value.
  slot(swapChain, 13, proc(self: ComP, bufferCount, width, height, newFormat,
      flags: uint32): Hr {.stdcall.})(swapChain, 0, width, height, 0, FrameLatencyFlag)

# ── Direct2D (ID2D1DeviceContext, which extends ID2D1RenderTarget) ──────────

proc createBrush(deviceContext: ComP, color: ColorF, outBrush: ptr ComP): Hr =
  ## ID2D1RenderTarget::CreateSolidColorBrush (slot 8).
  ##   deviceContext -- the device context to create the brush on
  ##   color         -- the brush's (constant) colour
  ##   outBrush      -- out: the created ID2D1SolidColorBrush
  ## Returns: an Hr; negative on failure. Brush properties argument is nil
  ## (accepts the default opacity of 1.0 and identity transform).
  var colorCopy = color
  slot(deviceContext, 8, proc(self: ComP, color: ptr ColorF, brushProps: pointer,
      outBrush: ptr ComP): Hr {.stdcall.})(deviceContext, addr colorCopy, nil, outBrush)

proc fillRect*(deviceContext: ComP, left, top, right, bottom: float32, brush: ComP) =
  ## ID2D1RenderTarget::FillRectangle (slot 17). Fills an axis-aligned
  ## rectangle with a solid brush.
  ##   deviceContext -- the device context to draw into
  ##   left, top, right, bottom -- rectangle edges, in DIPs
  ##   brush -- the (solid-colour) brush to fill with
  ## No return value.
  var rect = RectF(left: left, top: top, right: right, bottom: bottom)
  slot(deviceContext, 17, proc(self: ComP, rect: ptr RectF, brush: ComP) {.stdcall.})(
    deviceContext, addr rect, brush)

proc fillEllipse*(deviceContext: ComP, centerX, centerY, radiusX, radiusY: float32, brush: ComP) =
  ## ID2D1RenderTarget::FillEllipse (slot 21). Used to draw the round
  ## separator dot between ticker headlines.
  ##   deviceContext -- the device context to draw into
  ##   centerX, centerY -- ellipse centre, in DIPs
  ##   radiusX, radiusY -- horizontal / vertical radius, in DIPs (equal radii = a circle)
  ##   brush -- the (solid-colour) brush to fill with
  ## No return value.
  var ellipse = EllipseF(centerX: centerX, centerY: centerY, radiusX: radiusX, radiusY: radiusY)
  slot(deviceContext, 21, proc(self: ComP, ellipse: ptr EllipseF, brush: ComP) {.stdcall.})(
    deviceContext, addr ellipse, brush)

proc strokeEllipse*(deviceContext: ComP, centerX, centerY, radiusX, radiusY: float32, brush: ComP,
                    width: float32 = 1) =
  ## ID2D1RenderTarget::DrawEllipse (slot 20). Outline of an ellipse (gear ring).
  ##   brush -- stroke brush; width -- stroke width in DIPs. Stroke style is nil (solid).
  var ellipse = EllipseF(centerX: centerX, centerY: centerY, radiusX: radiusX, radiusY: radiusY)
  slot(deviceContext, 20, proc(self: ComP, ellipse: ptr EllipseF, brush: ComP, strokeWidth: float32,
      strokeStyle: pointer) {.stdcall.})(deviceContext, addr ellipse, brush, width, nil)

proc fillRoundedRect*(deviceContext: ComP, left, top, right, bottom, radius: float32, brush: ComP) =
  ## ID2D1RenderTarget::FillRoundedRectangle (slot 19; checked against d2d1.h:
  ## ...FillRectangle 17, DrawRoundedRectangle 18, FillRoundedRectangle 19).
  ##   left, top, right, bottom -- edges in DIPs; radius -- corner radius (both axes)
  var roundedRect = RoundedRectF(rect: RectF(left: left, top: top, right: right, bottom: bottom),
                        radiusX: radius, radiusY: radius)
  slot(deviceContext, 19, proc(self: ComP, roundedRect: ptr RoundedRectF, brush: ComP) {.stdcall.})(
    deviceContext, addr roundedRect, brush)

# nimqc:ignore(param-count) reason="ID2D1 DrawRoundedRectangle: edges, radius, brush, width"
proc strokeRoundedRect*(deviceContext: ComP, left, top, right, bottom, radius: float32, brush: ComP,
                        width: float32 = 1) =
  ## ID2D1RenderTarget::DrawRoundedRectangle (slot 18). Outline centred on the
  ## given edges (use +0.5 insets for crisp 1px lines). Stroke style is nil.
  var roundedRect = RoundedRectF(rect: RectF(left: left, top: top, right: right, bottom: bottom),
                        radiusX: radius, radiusY: radius)
  slot(deviceContext, 18, proc(self: ComP, rr: ptr RoundedRectF, brush: ComP, strokeWidth: float32,
      strokeStyle: pointer) {.stdcall.})(deviceContext, addr roundedRect, brush, width, nil)

proc drawLayout*(deviceContext: ComP, x, y: float32, layout, brush: ComP) =
  ## ID2D1RenderTarget::DrawTextLayout (slot 28). Draws a pre-measured
  ## IDWriteTextLayout (see `createLayout`) at a given origin.
  ##   deviceContext -- the device context to draw into
  ##   x, y   -- top-left origin to draw the layout at, in DIPs
  ##   layout -- the IDWriteTextLayout to draw (from `createLayout`)
  ##   brush  -- the (solid-colour) brush used for the glyphs
  ## No return value.
  ## D2D1_DRAW_TEXT_OPTIONS_NO_SNAP (1): keeps fractional x, so text scrolls sub-pixel.
  slot(deviceContext, 28, proc(self: ComP, origin: Pt2F, layout, brush: ComP,
      options: uint32) {.stdcall.})(deviceContext, Pt2F(x: x, y: y), layout, brush, 1)

proc pushClip*(deviceContext: ComP, left, top, right, bottom: float32) =
  ## ID2D1RenderTarget::PushAxisAlignedClip (slot 45). Restricts subsequent
  ## drawing to a rectangle until the matching `popClip`.
  ##   deviceContext -- the device context to clip
  ##   left, top, right, bottom -- clip rectangle edges, in DIPs
  ## No return value. D2D1_ANTIALIAS_MODE_ALIASED (1) is used for the clip
  ## edge, matching the sharp text edges used elsewhere.
  var rect = RectF(left: left, top: top, right: right, bottom: bottom)
  slot(deviceContext, 45, proc(self: ComP, rect: ptr RectF, antialiasMode: uint32) {.stdcall.})(
    deviceContext, addr rect, 1)

proc popClip*(deviceContext: ComP) =
  ## ID2D1RenderTarget::PopAxisAlignedClip (slot 46). Ends the clip region
  ## pushed by the matching `pushClip`.
  ##   deviceContext -- the device context to restore
  ## No return value.
  slot(deviceContext, 46, proc(self: ComP) {.stdcall.})(deviceContext)

type
  LayerParams = object
    ## D2D1_LAYER_PARAMETERS (the field order and types give the native 72-byte layout).
    contentBounds: RectF
    geometricMask: pointer
    maskAntialiasMode: uint32
    maskTransform: array[6, float32]   ## D2D1_MATRIX_3X2_F
    opacity: float32
    opacityBrush: pointer
    layerOptions: uint32

var gOpacityLayer: ComP   ## the layer of the open `pushOpacity` (one level; released by `popOpacity`)

proc pushOpacity*(deviceContext: ComP, alpha: float32) =
  ## Everything drawn until `popOpacity` is composited onto the target with opacity `alpha`.
  ## ID2D1RenderTarget::CreateLayer (slot 13, size nil = as big as the target) and
  ## ::PushLayer (slot 40). One level only: a second push before the pop is ignored.
  if gOpacityLayer != nil: return
  if slot(deviceContext, 13, proc(self: ComP, size: pointer, outLayer: ptr ComP): Hr {.stdcall.})(
      deviceContext, nil, addr gOpacityLayer) < 0: gOpacityLayer = nil; return
  ## Finite content bounds on purpose: with the "infinite" rect (+-FLT_MAX) Direct2D treats the layer as empty
  ## and nothing drawn inside it shows up.
  var params = LayerParams(contentBounds: RectF(left: 0, top: 0, right: 16384, bottom: 16384),
                           maskAntialiasMode: 1, maskTransform: [1'f32, 0, 0, 1, 0, 0], opacity: alpha)
  slot(deviceContext, 40, proc(self: ComP, params: ptr LayerParams, layer: ComP) {.stdcall.})(
    deviceContext, addr params, gOpacityLayer)

proc popOpacity*(deviceContext: ComP) =
  ## ID2D1RenderTarget::PopLayer (slot 41): ends the layer of `pushOpacity` and releases it.
  if gOpacityLayer == nil: return
  slot(deviceContext, 41, proc(self: ComP) {.stdcall.})(deviceContext)
  release(gOpacityLayer)

proc clear*(deviceContext: ComP, color: ColorF) =
  ## ID2D1RenderTarget::Clear (slot 47). Fills the entire render target with
  ## one colour, discarding whatever was drawn before.
  ##   deviceContext -- the device context to clear
  ##   color -- the fill colour (alpha honoured, since the swapchain is premultiplied)
  ## No return value.
  var colorCopy = color
  slot(deviceContext, 47, proc(self: ComP, color: ptr ColorF) {.stdcall.})(deviceContext, addr colorCopy)

proc beginDraw(deviceContext: ComP) =
  ## ID2D1RenderTarget::BeginDraw (slot 48). Must be called before any drawing
  ## calls; pairs with `endDraw`.
  ##   deviceContext -- the device context to start drawing on
  ## No return value.
  slot(deviceContext, 48, proc(self: ComP) {.stdcall.})(deviceContext)

proc endDraw(deviceContext: ComP): Hr =
  ## ID2D1RenderTarget::EndDraw (slot 49). Flushes and validates the frame's
  ## drawing commands.
  ##   deviceContext -- the device context to finish drawing on
  ## Returns: an Hr; negative (e.g. `DeviceRemoved`, `RecreateTarget`) means
  ## the device/target must be rebuilt. Tag-pointer out-params are nil (unused).
  slot(deviceContext, 49, proc(self: ComP, tag1, tag2: pointer): Hr {.stdcall.})(deviceContext, nil, nil)

proc setTarget(deviceContext: ComP, bitmap: ComP) =
  ## ID2D1DeviceContext::SetTarget (slot 74). Chooses which bitmap subsequent
  ## drawing calls render into.
  ##   deviceContext -- the device context to retarget
  ##   bitmap -- the ID2D1Bitmap1 to render into, or nil to unbind
  ## No return value.
  slot(deviceContext, 74, proc(self: ComP, bitmap: ComP) {.stdcall.})(deviceContext, bitmap)

# ── DirectWrite ──────────────────────────────────────────────────────────────

var gDWriteFactory: ComP
  ## The single process-wide IDWriteFactory, created on first use by
  ## `dwriteFactory` and never released (DirectWrite factories are meant to
  ## live for the process's lifetime).
var gpuFail*: tuple[line: int, hr: Hr]
  ## Diagnostics for the most recent `initGpu` failure: the source line of the
  ## failing `check`, and the HRESULT it failed with. Read by the caller after
  ## `initGpu` returns false, to log what went wrong.

proc dwriteFactory*(): ComP =
  ## Lazily creates (once) the process-wide, free-threaded IDWriteFactory.
  ## No parameters.
  ## Returns: the shared IDWriteFactory (never nil once DirectWrite is
  ## available; nil only if DWriteCreateFactory itself fails, which is not
  ## expected on any supported Windows version).
  if gDWriteFactory == nil:
    var iid = IidDWriteFactory
    discard DWriteCreateFactory(0, addr iid, addr gDWriteFactory)   # DWRITE_FACTORY_TYPE_SHARED
  gDWriteFactory

# Created eagerly at module init (single-threaded), so the lazy check above
# can never race when render and worker threads measure text concurrently.
discard dwriteFactory()

proc createFormat*(family: string, bold: bool, sizePx: float32,
                   centered: bool, wrap: bool = false): ComP =
  ## Creates an IDWriteTextFormat: by default single-line (no wrapping) and
  ## vertically centred; with `wrap` it is word-wrapped and top-aligned.
  ##   family   -- font family name (e.g. "Segoe UI")
  ##   bold     -- true for weight 700 (bold), false for 400 (regular)
  ##   sizePx   -- font size, in DIPs
  ##   centered -- true to centre text horizontally; false to left-align it
  ##   wrap     -- true for word-wrapped, top-aligned multi-line text
  ## Returns: the created IDWriteTextFormat, or nil on failure.
  let familyName = newWideCString(family)
  let localeName = newWideCString("en-us")
  let factory = dwriteFactory()
  if factory == nil: return nil
  ## IDWriteFactory::CreateTextFormat (slot 15).
  ## weight 700=bold/400=regular, style 0=normal, stretch 5=normal.
  let hresult = slot(factory, 15, proc(self: ComP, familyName, fontCollection: pointer,
      weight, style, stretch: uint32, sizePx: float32, localeName: pointer,
      outFormat: ptr ComP): Hr {.stdcall.})(
    factory, unsafeAddr familyName[0], nil, if bold: 700'u32 else: 400'u32, 0, 5, sizePx,
    unsafeAddr localeName[0], addr result)
  if hresult < 0: return nil
  let format = result
  ## IDWriteTextFormat: WordWrapping=NO_WRAP(1) (slot 5) so long headlines
  ## stay on one line, ParagraphAlignment=CENTER(2) for vertical centering
  ## (slot 4), TextAlignment=CENTER(2) or LEADING(0) horizontally (slot 3).
  ## `wrap` (newsboard): word-wrapped, top-aligned multi-line text for the hero summary.
  discard slot(format, 5, proc(self: ComP, wordWrapping: uint32): Hr {.stdcall.})(
    format, if wrap: 0'u32 else: 1'u32)
  discard slot(format, 4, proc(self: ComP, paragraphAlignment: uint32): Hr {.stdcall.})(
    format, if wrap: 0'u32 else: 2'u32)
  discard slot(format, 3, proc(self: ComP, textAlignment: uint32): Hr {.stdcall.})(
    format, if centered: 2'u32 else: 0'u32)

proc createLayout*(format: ComP, text: openArray[uint16], maxWidth, maxHeight: float32): ComP =
  ## IDWriteFactory::CreateTextLayout (slot 18). Measures and shapes `text`
  ## with `format` into a layout that can be drawn (`drawLayout`) or measured
  ## (`metrics`, `baseline`).
  ##   format    -- the IDWriteTextFormat to shape with (from `createFormat`)
  ##   text      -- NUL-terminated UTF-16 text (see tickerlayout.toUtf16Z); the
  ##                trailing NUL is excluded from the length passed to DirectWrite
  ##   maxWidth  -- layout box width, in DIPs (text is clipped/wrapped to this)
  ##   maxHeight -- layout box height, in DIPs
  ## Returns: the created IDWriteTextLayout, or nil on failure (including
  ## empty `text`, which has no terminator to strip).
  if text.len == 0: return nil
  doAssert text[text.high] == 0, "createLayout: text must be NUL-terminated"
  let factory = dwriteFactory()
  if factory == nil: return nil
  let hresult = slot(factory, 18, proc(self: ComP, text: pointer, textLength: uint32, format: ComP,
      maxWidth, maxHeight: float32, outLayout: ptr ComP): Hr {.stdcall.})(
    factory, unsafeAddr text[0], uint32(text.len - 1), format, maxWidth, maxHeight, addr result)
  if hresult < 0: result = nil

proc metrics*(layout: ComP): TextMetrics =
  ## IDWriteTextLayout::GetMetrics (slot 60). Reads the overall size the
  ## laid-out text ended up needing.
  ##   layout -- the IDWriteTextLayout to measure (from `createLayout`)
  ## Returns: the layout's TextMetrics (all fields zeroed if the call fails).
  discard slot(layout, 60, proc(self: ComP, outMetrics: ptr TextMetrics): Hr {.stdcall.})(
    layout, addr result)

proc baseline*(layout: ComP): float32 =
  ## Distance from the top of the (single) line to its baseline, used to
  ## vertically align text drawn with `drawLayout`.
  ##   layout -- the IDWriteTextLayout to measure (from `createLayout`); must be single-line
  ## Returns: the baseline offset, in DIPs.
  ## IDWriteTextLayout::GetLineMetrics (slot 59), for line 0.
  var lineMetrics: LineMetrics
  var actualLineCount: uint32        ## how many lines GetLineMetrics actually wrote (expected: 1)
  discard slot(layout, 59, proc(self: ComP, outMetrics: pointer, maxLineCount: uint32,
      outActualLineCount: ptr uint32): Hr {.stdcall.})(layout, addr lineMetrics, 1, addr actualLineCount)
  lineMetrics.baseline

# ── device / swapchain / composition lifecycle ───────────────────────────────

proc color*(red, green, blue: int, alpha: float32 = 1.0): ColorF =
  ## Converts a 0..255-per-channel colour to the 0.0..1.0-float ColorF Direct2D expects.
  ##   r, g, b -- channel values, 0..255
  ##   a       -- alpha, already 0.0..1.0 (default: fully opaque)
  ## Returns: the equivalent ColorF.
  ColorF(r: red.float32 / 255, g: green.float32 / 255, b: blue.float32 / 255, a: alpha)

proc rgbColor*(rgb: int, alpha: float32 = 1.0): ColorF =
  ## A 0xRRGGBB colour (the form palettes and settings store) as a ColorF.
  color((rgb shr 16) and 0xFF, (rgb shr 8) and 0xFF, rgb and 0xFF, alpha)

proc releaseGpu*(gpu: var Gpu) =
  ## Releases every COM object owned by `gpu`, in reverse creation order, and
  ## zeroes its size -- so `gpu` is safe to either re-initialize with `initGpu`
  ## or simply drop. Safe to call on an already-released/default `Gpu`.
  ##   gpu -- (in/out) the Gpu state to tear down
  ## No return value.
  if gpu.frameWaitHandle != 0: discard CloseHandle(gpu.frameWaitHandle); gpu.frameWaitHandle = 0
  if gpu.deviceContext != nil: setTarget(gpu.deviceContext, nil)
  for brush in gpu.brushes.mitems: release(brush)
  gpu.brushes = @[]
  release(gpu.targetBitmap); release(gpu.dcompVisual); release(gpu.dcompTarget)
  release(gpu.dcompDevice); release(gpu.swapChain); release(gpu.deviceContext); release(gpu.d2dDevice)
  release(gpu.dxgiDevice); release(gpu.d3dDevice)
  gpu.width = 0; gpu.height = 0

proc d3dDeviceOf*(gpu: Gpu): ComP = gpu.d3dDevice
  ## The ID3D11Device, for code that draws into the swapchain itself (the Dear ImGui dialogs).

proc swapChainOf*(gpu: Gpu): ComP = gpu.swapChain
  ## The IDXGISwapChain1 shown by the window's composition visual.

proc bindTarget(gpu: var Gpu): bool =
  ## Wraps the swapchain's current back buffer in a D2D bitmap and makes it
  ## the device context's render target. Called once from `initGpu` and again
  ## after every `resizeGpu`.
  ##   gpu -- (in/out) must already have a live swapChain and deviceContext;
  ##          `gpu.targetBitmap` is (re)created
  ## Returns: true on success; false (with `gpuFail` set) on failure. Does not
  ## release `gpu` itself on failure -- the caller does that.
  var backBufferSurface: ComP  ## the swapchain's back-buffer surface (IDXGISurface), released below
  let bufferResult = getBuffer(gpu.swapChain, 0, IidDxgiSurface, addr backBufferSurface)
  if bufferResult < 0: gpuFail = (-1, bufferResult); return false
  var bitmapProps = BitmapProps1(format: 87, alphaMode: 1, dpiX: 96, dpiY: 96,
                                 options: 3)   # B8G8R8A8_UNORM, premultiplied, TARGET | CANNOT_DRAW
  ## ID2D1DeviceContext::CreateBitmapFromDxgiSurface (slot 62).
  let hresult = slot(gpu.deviceContext, 62, proc(self: ComP, surface: ComP, props: ptr BitmapProps1,
      outBitmap: ptr ComP): Hr {.stdcall.})(
    gpu.deviceContext, backBufferSurface, addr bitmapProps, addr gpu.targetBitmap)
  release(backBufferSurface)
  if hresult < 0: gpuFail = (-2, hresult); return false
  setTarget(gpu.deviceContext, gpu.targetBitmap)
  true

proc setBrushColors*(gpu: var Gpu, colors: openArray[ColorF]): bool =
  ## (Re)creates every brush in `gpu.brushes` with the given colours, one
  ## brush per colour in the same order; call this whenever the colour
  ## palette (theme) changes.
  ##   gpu    -- (in/out) `gpu.brushes` is released and recreated in place
  ##   colors -- the new colour of each brush
  ## Returns: true if every brush was created successfully; false if the Gpu
  ## is uninitialized or any single one failed -- then `gpu.brushes` is left
  ## empty (never half-filled with nils) and `gpuFail` holds the HRESULT.
  if gpu.deviceContext == nil:
    for brush in gpu.brushes.mitems: release(brush)
    gpu.brushes.setLen(0)
    gpuFail = (-3, Hr(-1)); return false
  if gpu.brushes.len == colors.len and colors.len > 0 and gpu.brushes.allIt(it != nil):
    # same brush count (a theme change): recolour in place, no allocation, never
    # a moment without brushes. ID2D1SolidColorBrush::SetColor (slot 8).
    for index in 0 ..< colors.len:
      var colorCopy = colors[index]
      slot(gpu.brushes[index], 8, proc(self: ComP, color: ptr ColorF) {.stdcall.})(
        gpu.brushes[index], addr colorCopy)
    return true
  for brush in gpu.brushes.mitems: release(brush)
  gpu.brushes.setLen(colors.len)
  for index in 0 ..< colors.len:
    let hresult = createBrush(gpu.deviceContext, colors[index], addr gpu.brushes[index])
    if hresult < 0:
      gpuFail = (-3, hresult)
      for brush in gpu.brushes.mitems: release(brush)
      gpu.brushes.setLen(0)
      return false
  true

proc initGpu*(gpu: var Gpu, hwnd: HWND, width, height: int32, colors: openArray[ColorF]): bool =
  ## Builds the D3D/D2D/DXGI devices, the swapchain, the DirectComposition
  ## tree that displays it in `hwnd`, and the initial brush set.
  ##   gpu    -- (out) filled in on success; on failure, everything created so
  ##             far is released again and `gpu` is left at its zero value
  ##   hwnd   -- the window to composite the swapchain into
  ##   width, height -- initial back-buffer size, in pixels (clamped to >= 1)
  ##   colors -- initial colour of each brush (see `setBrushColors`)
  ## Returns: true on success; false (with `gpuFail` set) on any failure.
  ## (`gpuFail.line` is a source line, or -1 bindTarget/GetBuffer, -2 bindTarget/
  ## CreateBitmap, -3 setBrushColors.)
  releaseGpu(gpu)   # re-initializing a live Gpu must not leak its old objects
  gpu.width = max(width, 1); gpu.height = max(height, 1)

  ## D3D_DRIVER_TYPE_HARDWARE (1); D3D11_CREATE_DEVICE_BGRA_SUPPORT (0x20) so
  ## Direct2D can share the D3D device; D3D11_SDK_VERSION (7).
  var createResult = D3D11CreateDevice(nil, 1, nil, 0x20, nil, 0, 7, addr gpu.d3dDevice, nil, nil)
  if createResult < 0:   # no usable GPU: fall back to the D3D_DRIVER_TYPE_WARP (5) software rasterizer
    createResult = D3D11CreateDevice(nil, 5, nil, 0x20, nil, 0, 7, addr gpu.d3dDevice, nil, nil)
  template check(hresult: Hr) =
    ## Aborts `initGpu` on a failing HRESULT: records `gpuFail`, releases
    ## everything built so far, and returns false from the enclosing proc.
    ##   hresult -- the Hr to check; only negative values trigger the abort
    if hresult < 0: gpuFail = (instantiationInfo().line, hresult); releaseGpu(gpu); return false
  check createResult

  check queryInterface(gpu.d3dDevice, IidDxgiDevice, addr gpu.dxgiDevice)
  var creationProps = CreationProps()   # all zero: single-threaded, no debug layer, no options
  check D2D1CreateDevice(gpu.dxgiDevice, addr creationProps, addr gpu.d2dDevice)
  ## ID2D1Device::CreateDeviceContext (slot 4); options=0 (D2D1_DEVICE_CONTEXT_OPTIONS_NONE).
  check slot(gpu.d2dDevice, 4, proc(self: ComP, options: uint32, outContext: ptr ComP): Hr {.stdcall.})(
    gpu.d2dDevice, 0, addr gpu.deviceContext)
  ## ID2D1RenderTarget::SetDpi (slot 51) and SetTextAntialiasMode (slot 34);
  ## D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE (2) for crisp small ticker text.
  slot(gpu.deviceContext, 51, proc(self: ComP, dpiX, dpiY: float32) {.stdcall.})(gpu.deviceContext, 96, 96)
  slot(gpu.deviceContext, 34, proc(self: ComP, mode: uint32) {.stdcall.})(gpu.deviceContext, 2)

  var adapter: ComP  ## IDXGIAdapter that `dxgiDevice` runs on, released once `factory` is found
  var factory: ComP  ## IDXGIFactory2 used to create the swapchain, released once the swapchain exists
  ## IDXGIDevice::GetAdapter (slot 7), then IDXGIObject::GetParent (slot 6) to
  ## climb from the adapter back up to its owning IDXGIFactory2.
  check slot(gpu.dxgiDevice, 7, proc(self: ComP, outAdapter: ptr ComP): Hr {.stdcall.})(
    gpu.dxgiDevice, addr adapter)
  var factoryIid = IidDxgiFactory2  ## local copy so we can take its address for the GetParent call
  createResult = slot(adapter, 6, proc(self: ComP, iid: ptr ComGuid, outFactory: ptr ComP): Hr {.stdcall.})(
    adapter, addr factoryIid, addr factory)
  release(adapter)
  check createResult

  var swapDesc = SwapDesc(width: gpu.width.uint32, height: gpu.height.uint32, format: 87,
                          sampleCount: 1, bufferUsage: 0x20, bufferCount: 2,
                          scaling: 0, swapEffect: 3, alphaMode: 1,
                          flags: FrameLatencyFlag)  # B8G8R8A8_UNORM, RENDER_TARGET_OUTPUT,
                                                     # STRETCH, FLIP_SEQUENTIAL, premultiplied
  ## IDXGIFactory2::CreateSwapChainForComposition (slot 24): no target window --
  ## this swapchain is fed into the DirectComposition visual tree below.
  createResult = slot(factory, 24, proc(self: ComP, device: ComP, desc: ptr SwapDesc, restrictToOutput: pointer,
      outSwapChain: ptr ComP): Hr {.stdcall.})(factory, gpu.d3dDevice, addr swapDesc, nil, addr gpu.swapChain)
  release(factory)
  check createResult

  # Pace on the swapchain's waitable object with at most one frame queued:
  # a frame of latency less than Present(1,0) alone, and an even frame interval.
  var swapChain2: ComP  ## IDXGISwapChain2 view of `gpu.swapChain`, only needed transiently here
  if queryInterface(gpu.swapChain, IidDxgiSwapChain2, addr swapChain2) >= 0:
    ## IDXGISwapChain2::SetMaximumFrameLatency (slot 31) and
    ## ::GetFrameLatencyWaitableObject (slot 33).
    discard slot(swapChain2, 31, proc(self: ComP, maxLatency: uint32): Hr {.stdcall.})(swapChain2, 1)
    gpu.frameWaitHandle = slot(swapChain2, 33, proc(self: ComP): HANDLE {.stdcall.})(swapChain2)
    release(swapChain2)

  var dcompDeviceIid = IidDCompDevice  ## local copy so we can take its address for DCompositionCreateDevice
  check DCompositionCreateDevice(gpu.dxgiDevice, addr dcompDeviceIid, addr gpu.dcompDevice)
  ## IDCompositionDevice::CreateTargetForHwnd (slot 6, topmost=TRUE) and
  ## ::CreateVisual (slot 7).
  check slot(gpu.dcompDevice, 6, proc(self: ComP, hwnd: HWND, topmost: int32,
      outTarget: ptr ComP): Hr {.stdcall.})(gpu.dcompDevice, hwnd, 1, addr gpu.dcompTarget)
  check slot(gpu.dcompDevice, 7, proc(self: ComP, outVisual: ptr ComP): Hr {.stdcall.})(
    gpu.dcompDevice, addr gpu.dcompVisual)
  ## Wire visual -> swapchain content, target -> root visual, then publish:
  ## IDCompositionVisual::SetContent (slot 15), IDCompositionTarget::SetRoot
  ## (slot 3), IDCompositionDevice::Commit (slot 3).
  check slot(gpu.dcompVisual, 15, proc(self: ComP, content: ComP): Hr {.stdcall.})(
    gpu.dcompVisual, gpu.swapChain)
  check slot(gpu.dcompTarget, 3, proc(self: ComP, rootVisual: ComP): Hr {.stdcall.})(
    gpu.dcompTarget, gpu.dcompVisual)
  check slot(gpu.dcompDevice, 3, proc(self: ComP): Hr {.stdcall.})(gpu.dcompDevice)

  if not bindTarget(gpu): releaseGpu(gpu); return false
  if not setBrushColors(gpu, colors): releaseGpu(gpu); return false
  true

proc resizeGpu*(gpu: var Gpu, width, height: int32): bool =
  ## Resizes the swapchain's back buffers to match a new window size, and
  ## rebuilds the D2D target bitmap around the new buffer. A no-op if the
  ## size hasn't actually changed.
  ##   gpu    -- (in/out) must already be initialized (`initGpu` succeeded)
  ##   width, height -- new back-buffer size, in pixels (clamped to >= 1)
  ## Returns: true on success (including the no-op case); false if
  ## ResizeBuffers or the target rebuild failed. After a failure there is no
  ## render target and `gpu.width`/`height` are 0, so a retry always does real
  ## work; if retries keep failing the caller should `releaseGpu` + `initGpu`.
  let newWidth = max(width, 1)
  let newHeight = max(height, 1)
  if gpu.targetBitmap != nil and newWidth == gpu.width and newHeight == gpu.height: return true
  setTarget(gpu.deviceContext, nil)   # drop the reference to the old back buffer first
  release(gpu.targetBitmap)
  gpu.width = 0; gpu.height = 0       # "no valid target" until everything below succeeds
  if resizeBuffers(gpu.swapChain, newWidth.uint32, newHeight.uint32) < 0: return false
  if not bindTarget(gpu): return false
  gpu.width = newWidth; gpu.height = newHeight
  true

proc beginFrame*(gpu: Gpu) =
  ## Starts a new frame's drawing commands on `gpu`'s device context.
  ##   gpu -- the initialized Gpu to draw with
  ## No return value.
  beginDraw(gpu.deviceContext)

proc endDrawFrame*(gpu: Gpu): Hr =
  ## Finishes the current frame's drawing commands.
  ##   gpu -- the Gpu that `beginFrame` was called on
  ## Returns: an Hr; failing HRESULTs (`DeviceRemoved`/`DeviceReset`/
  ## `RecreateTarget`) mean the caller must releaseGpu + re-init.
  endDraw(gpu.deviceContext)

proc presentFrame*(gpu: Gpu): Hr =
  ## Presents the finished frame to the screen, paced to vsync.
  ##   gpu -- the Gpu whose swapchain to present
  ## Returns: an Hr; may be `Occluded` (window fully hidden, nothing drawn) as
  ## well as an outright failure. Blocks up to one frame, so call it without
  ## holding any locks.
  present(gpu.swapChain, 1, 0)

proc waitFrame*(gpu: Gpu, milliseconds: uint32) =
  ## Blocks the calling (render) thread until the swapchain can accept
  ## another frame, or until `ms` milliseconds pass -- whichever comes first.
  ##   gpu -- the Gpu to wait on
  ##   ms  -- maximum time to wait, in milliseconds
  ## No return value. A no-op if this swapchain has no frame-latency waitable
  ## object (`gpu.frameWaitHandle == 0`).
  if gpu.frameWaitHandle != 0: discard WaitForSingleObject(gpu.frameWaitHandle, DWORD(milliseconds))
