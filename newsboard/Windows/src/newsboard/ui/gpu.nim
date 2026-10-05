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
from std/math import ceil

type
  ComObj* = object
    ## The common header every COM interface starts with: a pointer to its
    ## vtable (array of method pointers). We never model the interface-specific
    ## fields after it -- everything is reached through `vtbl` and `slot`.
    vtbl*: ptr UncheckedArray[pointer]   ## the interface's vtable (array of method function pointers)
  ComP* = ptr ComObj                     ## a COM interface pointer (`nil` means "not created" / "released")
  Hr* = int32                            ## HRESULT: negative = failure, >= 0 = success (0 = S_OK)

  Guid = object
    ## Binary layout of a Win32 GUID (16 bytes total), used to identify which
    ## COM interface to fetch from QueryInterface or to create.
    data1: uint32          ## first 4 bytes
    data2, data3: uint16   ## next 2 + 2 bytes
    data4: array[8, uint8] ## last 8 bytes, taken verbatim from the header's byte list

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

  Brush* = enum
    ## Every solid-colour brush the ticker draws with, recreated whenever the
    ## colour palette (light/dark theme) changes; see `setBrushColors`.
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
    brushes*: array[Brush, ComP]  ## one ID2D1SolidColorBrush per `Brush` role, see `setBrushColors`
    themeGen*: int          ## palette "generation" counter the brushes were last built for
                             ## (compared against TickerState.palette generation to know when to rebuild)
    frameWaitHandle: HANDLE ## signalled by DXGI when the swapchain can accept another frame;
                             ## 0 if the swapchain doesn't support frame-latency waiting
    width*, height*: int32  ## current back-buffer size in pixels (as last passed to initGpu/resizeGpu)

const
  FrameLatencyFlag = 0x40'u32    ## DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT:
                                  ## lets us fetch a waitable handle for frame pacing (see `waitFrame`)
  DeviceRemoved* = cast[Hr](0x887A0005'u32)  ## DXGI_ERROR_DEVICE_REMOVED: GPU driver reset/crashed/unplugged
  DeviceReset*   = cast[Hr](0x887A0007'u32)  ## DXGI_ERROR_DEVICE_RESET: GPU device was reset
  RecreateTarget* = cast[Hr](0x8899000C'u32) ## D2DERR_RECREATE_TARGET: the D2D target must be rebuilt
  Occluded*      = Hr(0x087A0001)             ## DXGI_STATUS_OCCLUDED: window fully hidden, Present() was a no-op

let
  ## Interface IDs (IIDs), used with QueryInterface / the *CreateDevice calls
  ## to say which COM interface we want back. Each one identifies exactly one
  ## interface; the names say which.
  IidDxgiDevice   = Guid(data1: 0x54ec77fa'u32, data2: 0x1377, data3: 0x44e6,
    data4: [0x8c'u8, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c])          ## IID_IDXGIDevice
  IidDxgiFactory2 = Guid(data1: 0x50c83a1c'u32, data2: 0xe072, data3: 0x4c48,
    data4: [0x87'u8, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0])          ## IID_IDXGIFactory2
  IidDxgiSwapChain2 = Guid(data1: 0xa8be2ac4'u32, data2: 0x199f, data3: 0x4946,
    data4: [0xb3'u8, 0x31, 0x79, 0x59, 0x9f, 0xb9, 0x8d, 0xe7])          ## IID_IDXGISwapChain2
  IidDxgiSurface  = Guid(data1: 0xcafcb56c'u32, data2: 0x6ac3, data3: 0x4889,
    data4: [0xbf'u8, 0x47, 0x9e, 0x23, 0xbb, 0xd2, 0x60, 0xec])          ## IID_IDXGISurface
  IidDWriteFactory = Guid(data1: 0xb859ee5a'u32, data2: 0xd838, data3: 0x4b5b,
    data4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])          ## IID_IDWriteFactory
  IidDCompDevice  = Guid(data1: 0xc37ea93a'u32, data2: 0xe7aa, data3: 0x450d,
    data4: [0xb1'u8, 0x6f, 0x97, 0x46, 0xcb, 0x04, 0x07, 0xf3])          ## IID_IDCompositionDevice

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
    iid: ptr Guid,          # IID of the factory interface to create (we pass IidDWriteFactory)
    outFactory: ptr ComP   # out: the created IDWriteFactory
    ): Hr {.stdcall, dynlib: "dwrite.dll", importc.}

proc DCompositionCreateDevice(
    dxgiDevice: ComP,     # the IDXGIDevice the composition device will render through
    iid: ptr Guid,         # IID of the device interface to create (we pass IidDCompDevice)
    outDevice: ptr ComP   # out: the created IDCompositionDevice
    ): Hr {.stdcall, dynlib: "dcomp.dll", importc.}

template slot(obj: ComP, index: int, ProcType: typedesc): untyped =
  ## Reads vtable slot `index` off `obj` (a COM interface pointer) and casts
  ## it to a callable of type `ProcType`. The caller must then invoke the
  ## result with `obj` as the first ("this") argument, exactly like every COM
  ## method call does in C++.
  ##   obj      -- the COM interface pointer whose vtable to index into
  ##   index    -- zero-based vtable slot (method position in the interface)
  ##   ProcType -- a `proc(self: ComP, ...): T {.stdcall.}` type matching that method's signature
  ## Returns: the vtable entry, cast to `ProcType` (a callable function pointer).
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

proc queryInterface(obj: ComP, iid: Guid, outObj: ptr ComP): Hr =
  ## IUnknown::QueryInterface (slot 0, universal for every COM interface).
  ## Asks `obj` for a pointer to one of the other COM interfaces it implements.
  ##   obj    -- the interface pointer to query
  ##   iid    -- the IID of the interface being requested
  ##   outObj -- out: the requested interface pointer, or nil on failure
  ## Returns: an Hr; negative means `obj` does not implement that interface.
  var iidCopy = iid
  slot(obj, 0, proc(self: ComP, iid: ptr Guid, outObj: ptr ComP): Hr {.stdcall.})(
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

proc getBuffer(swapChain: ComP, bufferIndex: uint32, iid: Guid, outSurface: ptr ComP): Hr =
  ## IDXGISwapChain::GetBuffer (slot 9). Fetches one of the swapchain's back-buffer surfaces.
  ##   swapChain   -- the swapchain to fetch a buffer from
  ##   bufferIndex -- which back buffer (we always pass 0, the current one)
  ##   iid         -- IID of the surface interface wanted (we pass IidDxgiSurface)
  ##   outSurface  -- out: the requested IDXGISurface
  ## Returns: an Hr; negative on failure.
  var iidCopy = iid
  slot(swapChain, 9, proc(self: ComP, bufferIndex: uint32, iid: ptr Guid,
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
  var rr = RoundedRectF(rect: RectF(left: left, top: top, right: right, bottom: bottom),
                        radiusX: radius, radiusY: radius)
  slot(deviceContext, 19, proc(self: ComP, rr: ptr RoundedRectF, brush: ComP) {.stdcall.})(
    deviceContext, addr rr, brush)

proc strokeRoundedRect*(deviceContext: ComP, left, top, right, bottom, radius: float32, brush: ComP,
                        width: float32 = 1) =
  ## ID2D1RenderTarget::DrawRoundedRectangle (slot 18). Outline centred on the
  ## given edges (use +0.5 insets for crisp 1px lines). Stroke style is nil.
  var rr = RoundedRectF(rect: RectF(left: left, top: top, right: right, bottom: bottom),
                        radiusX: radius, radiusY: radius)
  slot(deviceContext, 18, proc(self: ComP, rr: ptr RoundedRectF, brush: ComP, strokeWidth: float32,
      strokeStyle: pointer) {.stdcall.})(deviceContext, addr rr, brush, width, nil)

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

proc createFormat*(family: string, bold: bool, sizePx: float32,
                   centered: bool, wrap: bool = false): ComP =
  ## Creates a single-line, vertically centred IDWriteTextFormat; horizontally
  ## centred too if `centered` is set.
  ##   family   -- font family name (e.g. "Segoe UI")
  ##   bold     -- true for weight 700 (bold), false for 400 (regular)
  ##   sizePx   -- font size, in DIPs
  ##   centered -- true to centre text horizontally; false to left-align it
  ## Returns: the created IDWriteTextFormat, or nil on failure.
  let familyName = newWideCString(family)
  let localeName = newWideCString("en-us")
  let factory = dwriteFactory()
  ## IDWriteFactory::CreateTextFormat (slot 15).
  ## weight 700=bold/400=regular, style 0=normal, stretch 5=normal.
  let hr = slot(factory, 15, proc(self: ComP, familyName, fontCollection: pointer,
      weight, style, stretch: uint32, sizePx: float32, localeName: pointer,
      outFormat: ptr ComP): Hr {.stdcall.})(
    factory, unsafeAddr familyName[0], nil, if bold: 700'u32 else: 400'u32, 0, 5, sizePx,
    unsafeAddr localeName[0], addr result)
  if hr < 0: return nil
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
  ## Returns: the created IDWriteTextLayout, or nil on failure.
  let factory = dwriteFactory()
  let hr = slot(factory, 18, proc(self: ComP, text: pointer, textLength: uint32, format: ComP,
      maxWidth, maxHeight: float32, outLayout: ptr ComP): Hr {.stdcall.})(
    factory, unsafeAddr text[0], uint32(text.len - 1), format, maxWidth, maxHeight, addr result)
  if hr < 0: result = nil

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
  ## IDWriteTextLayout::GetLineMetrics (slot 59); each DWRITE_LINE_METRICS
  ## entry is [length, trailingWhitespaceLength, newlineLength, height,
  ## baseline, isTrimmed] -- we only need index 4 (baseline), for line 0.
  var lineMetrics: array[6, uint32]  ## room for exactly one DWRITE_LINE_METRICS entry
  var actualLineCount: uint32        ## how many lines GetLineMetrics actually wrote (expected: 1)
  discard slot(layout, 59, proc(self: ComP, outMetrics: pointer, maxLineCount: uint32,
      outActualLineCount: ptr uint32): Hr {.stdcall.})(layout, addr lineMetrics, 1, addr actualLineCount)
  cast[float32](lineMetrics[4])

# ── device / swapchain / composition lifecycle ───────────────────────────────

proc color*(r, g, b: int, a: float32 = 1.0): ColorF =
  ## Converts a 0..255-per-channel colour to the 0.0..1.0-float ColorF Direct2D expects.
  ##   r, g, b -- channel values, 0..255
  ##   a       -- alpha, already 0.0..1.0 (default: fully opaque)
  ## Returns: the equivalent ColorF.
  ColorF(r: r.float32 / 255, g: g.float32 / 255, b: b.float32 / 255, a: a)

proc releaseGpu*(gpu: var Gpu) =
  ## Releases every COM object owned by `gpu`, in reverse creation order, and
  ## zeroes its size -- so `gpu` is safe to either re-initialize with `initGpu`
  ## or simply drop. Safe to call on an already-released/default `Gpu`.
  ##   gpu -- (in/out) the Gpu state to tear down
  ## No return value.
  if gpu.frameWaitHandle != 0: discard CloseHandle(gpu.frameWaitHandle); gpu.frameWaitHandle = 0
  if gpu.deviceContext != nil: setTarget(gpu.deviceContext, nil)
  for brush in gpu.brushes.mitems: release(brush)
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
  let hr = slot(gpu.deviceContext, 62, proc(self: ComP, surface: ComP, props: ptr BitmapProps1,
      outBitmap: ptr ComP): Hr {.stdcall.})(
    gpu.deviceContext, backBufferSurface, addr bitmapProps, addr gpu.targetBitmap)
  release(backBufferSurface)
  if hr < 0: gpuFail = (-2, hr); return false
  setTarget(gpu.deviceContext, gpu.targetBitmap)
  true

proc setBrushColors*(gpu: var Gpu, colors: array[Brush, ColorF]): bool =
  ## (Re)creates every brush in `gpu.brushes` with the given colours; call
  ## this whenever the colour palette (theme) changes.
  ##   gpu    -- (in/out) `gpu.brushes` is released and recreated in place
  ##   colors -- the new colour for each `Brush` role
  ## Returns: true if every brush was created successfully; false (leaving
  ## some brushes possibly nil) if any single one failed.
  for brush in Brush:
    release(gpu.brushes[brush])
    if createBrush(gpu.deviceContext, colors[brush], addr gpu.brushes[brush]) < 0: return false
  true

proc initGpu*(gpu: var Gpu, hwnd: HWND, width, height: int32, colors: array[Brush, ColorF]): bool =
  ## Builds the D3D/D2D/DXGI devices, the swapchain, the DirectComposition
  ## tree that displays it in `hwnd`, and the initial brush set.
  ##   gpu    -- (out) filled in on success; on failure, everything created so
  ##             far is released again and `gpu` is left at its zero value
  ##   hwnd   -- the window to composite the swapchain into
  ##   width, height -- initial back-buffer size, in pixels (clamped to >= 1)
  ##   colors -- initial colour for each `Brush` role
  ## Returns: true on success; false (with `gpuFail` set) on any failure.
  gpu.width = max(width, 1); gpu.height = max(height, 1)

  ## D3D_DRIVER_TYPE_HARDWARE (1); D3D11_CREATE_DEVICE_BGRA_SUPPORT (0x20) so
  ## Direct2D can share the D3D device; D3D11_SDK_VERSION (7).
  var hr = D3D11CreateDevice(nil, 1, nil, 0x20, nil, 0, 7, addr gpu.d3dDevice, nil, nil)
  if hr < 0:   # no usable GPU: fall back to the D3D_DRIVER_TYPE_WARP (5) software rasterizer
    hr = D3D11CreateDevice(nil, 5, nil, 0x20, nil, 0, 7, addr gpu.d3dDevice, nil, nil)
  template check(hresult: Hr) =
    ## Aborts `initGpu` on a failing HRESULT: records `gpuFail`, releases
    ## everything built so far, and returns false from the enclosing proc.
    ##   hresult -- the Hr to check; only negative values trigger the abort
    if hresult < 0: gpuFail = (instantiationInfo().line, hresult); releaseGpu(gpu); return false
  check hr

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
  hr = slot(adapter, 6, proc(self: ComP, iid: ptr Guid, outFactory: ptr ComP): Hr {.stdcall.})(
    adapter, addr factoryIid, addr factory)
  release(adapter)
  check hr

  var swapDesc = SwapDesc(width: gpu.width.uint32, height: gpu.height.uint32, format: 87,
                          sampleCount: 1, bufferUsage: 0x20, bufferCount: 2,
                          scaling: 0, swapEffect: 3, alphaMode: 1,
                          flags: FrameLatencyFlag)  # B8G8R8A8_UNORM, RENDER_TARGET_OUTPUT,
                                                     # STRETCH, FLIP_SEQUENTIAL, premultiplied
  ## IDXGIFactory2::CreateSwapChainForComposition (slot 24): no target window --
  ## this swapchain is fed into the DirectComposition visual tree below.
  hr = slot(factory, 24, proc(self: ComP, device: ComP, desc: ptr SwapDesc, restrictToOutput: pointer,
      outSwapChain: ptr ComP): Hr {.stdcall.})(factory, gpu.d3dDevice, addr swapDesc, nil, addr gpu.swapChain)
  release(factory)
  check hr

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
  ## ResizeBuffers or the target rebuild failed (`gpu` is left released of
  ## its target bitmap, but otherwise still initialized).
  let newWidth = max(width, 1)
  let newHeight = max(height, 1)
  if newWidth == gpu.width and newHeight == gpu.height: return true
  setTarget(gpu.deviceContext, nil)   # drop the reference to the old back buffer first
  release(gpu.targetBitmap)
  if resizeBuffers(gpu.swapChain, newWidth.uint32, newHeight.uint32) < 0: return false
  gpu.width = newWidth; gpu.height = newHeight
  bindTarget(gpu)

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

proc waitFrame*(gpu: Gpu, ms: uint32) =
  ## Blocks the calling (render) thread until the swapchain can accept
  ## another frame, or until `ms` milliseconds pass -- whichever comes first.
  ##   gpu -- the Gpu to wait on
  ##   ms  -- maximum time to wait, in milliseconds
  ## No return value. A no-op if this swapchain has no frame-latency waitable
  ## object (`gpu.frameWaitHandle == 0`).
  if gpu.frameWaitHandle != 0: discard WaitForSingleObject(gpu.frameWaitHandle, DWORD(ms))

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
  ClsidWicImagingFactory = Guid(data1: 0xcacaf262'u32, data2: 0x9370, data3: 0x4615,
    data4: [0xa1'u8, 0x3b, 0x9f, 0x55, 0x39, 0xda, 0x4c, 0x0a])          ## CLSID_WICImagingFactory
  IidWicImagingFactory = Guid(data1: 0xec5ec8a9'u32, data2: 0xc395, data3: 0x4314,
    data4: [0x9c'u8, 0x77, 0x54, 0xd7, 0xa9, 0x35, 0xff, 0x70])          ## IID_IWICImagingFactory
  GuidWicPixelFormat32bppPBGRA = Guid(data1: 0x6fddc324'u32, data2: 0x4e03, data3: 0x4bfe,
    data4: [0xb1'u8, 0x85, 0x3d, 0x77, 0x76, 0x8d, 0xc9, 0x10])          ## GUID_WICPixelFormat32bppPBGRA

proc comInitializeEx(reserved: pointer, coInit: uint32): Hr {.stdcall, dynlib: "ole32.dll", importc: "CoInitializeEx".}
proc comCreateInstance(clsid: ptr Guid, outer: pointer, clsContext: uint32, iid: ptr Guid,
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
  if slot(formatConverter, 8, proc(self: ComP, source: ComP, format: ptr Guid, dither: uint32, palette: pointer,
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
