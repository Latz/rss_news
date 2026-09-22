## Direct2D / DirectWrite / DirectComposition plumbing (hand-written COM
## vtable bindings -- winim has none for these). Vtable slot numbers were
## checked against the mingw-w64 headers (offsetof on the *Vtbl structs;
## dcomp.h by reading), because a wrong index is silent memory corruption.
##
## Ownership: `Gpu` and everything in it belongs to the render thread only.
## The DirectWrite factory/formats/layouts are free-threaded and shared.

import winim/lean

type
  ComObj* = object
    vtbl*: ptr UncheckedArray[pointer]
  ComP* = ptr ComObj
  Hr* = int32
  Guid = object
    d1: uint32
    d2, d3: uint16
    d4: array[8, uint8]

  Pt2F = object
    x, y: float32
  ColorF* = object
    r*, g*, b*, a*: float32
  RectF* = object
    l*, t*, r*, b*: float32
  EllipseF = object
    x, y, rx, ry: float32
  CreationProps = object
    threadingMode, debugLevel, options: uint32
  SwapDesc = object
    width, height, format: uint32
    stereo: int32
    sampleCount, sampleQuality: uint32
    bufferUsage, bufferCount, scaling, swapEffect, alphaMode, flags: uint32
  BitmapProps1 = object
    format, alphaMode: uint32
    dpiX, dpiY: float32
    options: uint32
    colorContext: pointer
  TextMetrics* = object
    left*, top*, width*, widthIncludingTrailingWhitespace*, height*: float32
    layoutWidth*, layoutHeight*: float32
    maxBidiReorderingDepth*, lineCount*: uint32

  Brush* = enum
    brNew, brOld, brNormal, brAccent, brHamBg, brHamIcon, brLoad, brHighlight

  Gpu* = object
    d3d, dxgiDev, d2dDev, swap, bitmap: ComP
    dc*: ComP
    dcompDev, dcompTarget, dcompVisual: ComP
    brushes*: array[Brush, ComP]
    themeGen*: int      # palette generation the brushes were built for
    frameWait: HANDLE   # signalled when the swapchain can take another frame
    w*, h*: int32

const
  FrameLatencyFlag = 0x40'u32   # DXGI_SWAP_CHAIN_FLAG_FRAME_LATENCY_WAITABLE_OBJECT
  DeviceRemoved* = cast[Hr](0x887A0005'u32)
  DeviceReset*   = cast[Hr](0x887A0007'u32)
  RecreateTarget* = cast[Hr](0x8899000C'u32)
  Occluded*      = Hr(0x087A0001)

let
  IidDxgiDevice   = Guid(d1: 0x54ec77fa'u32, d2: 0x1377, d3: 0x44e6,
    d4: [0x8c'u8, 0x32, 0x88, 0xfd, 0x5f, 0x44, 0xc8, 0x4c])
  IidDxgiFactory2 = Guid(d1: 0x50c83a1c'u32, d2: 0xe072, d3: 0x4c48,
    d4: [0x87'u8, 0xb0, 0x36, 0x30, 0xfa, 0x36, 0xa6, 0xd0])
  IidDxgiSwapChain2 = Guid(d1: 0xa8be2ac4'u32, d2: 0x199f, d3: 0x4946,
    d4: [0xb3'u8, 0x31, 0x79, 0x59, 0x9f, 0xb9, 0x8d, 0xe7])
  IidDxgiSurface  = Guid(d1: 0xcafcb56c'u32, d2: 0x6ac3, d3: 0x4889,
    d4: [0xbf'u8, 0x47, 0x9e, 0x23, 0xbb, 0xd2, 0x60, 0xec])
  IidDWriteFactory = Guid(d1: 0xb859ee5a'u32, d2: 0xd838, d3: 0x4b5b,
    d4: [0xa2'u8, 0xe8, 0x1a, 0xdc, 0x7d, 0x93, 0xdb, 0x48])
  IidDCompDevice  = Guid(d1: 0xc37ea93a'u32, d2: 0xe7aa, d3: 0x450d,
    d4: [0xb1'u8, 0x6f, 0x97, 0x46, 0xcb, 0x04, 0x07, 0xf3])

proc D3D11CreateDevice(adapter: pointer, driverType: uint32, software: pointer,
    flags: uint32, levels: pointer, nLevels, sdk: uint32, dev: ptr ComP,
    level: pointer, ctx: pointer): Hr {.stdcall, dynlib: "d3d11.dll", importc.}
proc D2D1CreateDevice(dxgi: ComP, props: ptr CreationProps,
    dev: ptr ComP): Hr {.stdcall, dynlib: "d2d1.dll", importc.}
proc DWriteCreateFactory(kind: uint32, iid: ptr Guid,
    fac: ptr ComP): Hr {.stdcall, dynlib: "dwrite.dll", importc.}
proc DCompositionCreateDevice(dxgi: ComP, iid: ptr Guid,
    dev: ptr ComP): Hr {.stdcall, dynlib: "dcomp.dll", importc.}

template slot(o: ComP, i: int, T: typedesc): untyped = cast[T](o.vtbl[i])

proc release*(p: var ComP) =
  if p != nil:
    discard slot(p, 2, proc(t: ComP): uint32 {.stdcall.})(p)
    p = nil

proc qi(p: ComP, iid: Guid, res: ptr ComP): Hr =
  var g = iid
  slot(p, 0, proc(t: ComP, i: ptr Guid, r: ptr ComP): Hr {.stdcall.})(p, addr g, res)

# ── DXGI ─────────────────────────────────────────────────────────────────────

proc present(sc: ComP, sync, flags: uint32): Hr =
  slot(sc, 8, proc(t: ComP, a, b: uint32): Hr {.stdcall.})(sc, sync, flags)

proc getBuffer(sc: ComP, i: uint32, iid: Guid, res: ptr ComP): Hr =
  var g = iid
  slot(sc, 9, proc(t: ComP, i: uint32, g: ptr Guid, r: ptr ComP): Hr {.stdcall.})(sc, i, addr g, res)

proc resizeBuffers(sc: ComP, w, h: uint32): Hr =
  slot(sc, 13, proc(t: ComP, n, w, h, fmt, fl: uint32): Hr {.stdcall.})(sc, 0, w, h, 0, FrameLatencyFlag)

# ── Direct2D (ID2D1DeviceContext) ────────────────────────────────────────────

proc createBrush(dc: ComP, c: ColorF, res: ptr ComP): Hr =
  var col = c
  slot(dc, 8, proc(t: ComP, c: ptr ColorF, p: pointer, r: ptr ComP): Hr {.stdcall.})(dc, addr col, nil, res)

proc fillRect*(dc: ComP, l, t, r, b: float32, br: ComP) =
  var rc = RectF(l: l, t: t, r: r, b: b)
  slot(dc, 17, proc(t: ComP, r: ptr RectF, b: ComP) {.stdcall.})(dc, addr rc, br)

proc fillEllipse*(dc: ComP, cx, cy, rx, ry: float32, br: ComP) =
  var e = EllipseF(x: cx, y: cy, rx: rx, ry: ry)
  slot(dc, 21, proc(t: ComP, e: ptr EllipseF, b: ComP) {.stdcall.})(dc, addr e, br)

proc drawLayout*(dc: ComP, x, y: float32, layout, br: ComP) =
  ## D2D1_DRAW_TEXT_OPTIONS_NO_SNAP (1): keeps fractional x, so text scrolls sub-pixel.
  slot(dc, 28, proc(t: ComP, o: Pt2F, l, b: ComP, opt: uint32) {.stdcall.})(
    dc, Pt2F(x: x, y: y), layout, br, 1)

proc pushClip*(dc: ComP, l, t, r, b: float32) =
  var rc = RectF(l: l, t: t, r: r, b: b)
  slot(dc, 45, proc(t: ComP, r: ptr RectF, aa: uint32) {.stdcall.})(dc, addr rc, 1) # ALIASED

proc popClip*(dc: ComP) =
  slot(dc, 46, proc(t: ComP) {.stdcall.})(dc)

proc clear*(dc: ComP, c: ColorF) =
  var col = c
  slot(dc, 47, proc(t: ComP, c: ptr ColorF) {.stdcall.})(dc, addr col)

proc beginDraw(dc: ComP) =
  slot(dc, 48, proc(t: ComP) {.stdcall.})(dc)

proc endDraw(dc: ComP): Hr =
  slot(dc, 49, proc(t: ComP, a, b: pointer): Hr {.stdcall.})(dc, nil, nil)

proc setTarget(dc: ComP, bmp: ComP) =
  slot(dc, 74, proc(t: ComP, b: ComP) {.stdcall.})(dc, bmp)

# ── DirectWrite ──────────────────────────────────────────────────────────────

var gDWrite: ComP
var gpuFail*: tuple[line: int, hr: Hr]   # last initGpu failure, for diagnostics

proc dwriteFactory*(): ComP =
  if gDWrite == nil:
    var g = IidDWriteFactory
    discard DWriteCreateFactory(0, addr g, addr gDWrite)   # DWRITE_FACTORY_TYPE_SHARED
  gDWrite

proc createFormat*(family: string, bold: bool, sizePx: float32,
                   centered: bool): ComP =
  ## Single-line, vertically centred text format; horizontally centred if `centered`.
  let fam = newWideCString(family)
  let loc = newWideCString("en-us")
  let f = dwriteFactory()
  let hr = slot(f, 15, proc(t: ComP, fam: pointer, coll: pointer, weight, style,
      stretch: uint32, size: float32, loc: pointer, res: ptr ComP): Hr {.stdcall.})(
    f, unsafeAddr fam[0], nil, if bold: 700 else: 400, 0, 5, sizePx,
    unsafeAddr loc[0], addr result)
  if hr < 0: return nil
  let fmt = result
  discard slot(fmt, 5, proc(t: ComP, v: uint32): Hr {.stdcall.})(fmt, 1)          # NO_WRAP
  discard slot(fmt, 4, proc(t: ComP, v: uint32): Hr {.stdcall.})(fmt, 2)          # paragraph: CENTER (0 near, 1 far)
  discard slot(fmt, 3, proc(t: ComP, v: uint32): Hr {.stdcall.})(fmt, if centered: 2 else: 0)

proc createLayout*(fmt: ComP, text: openArray[uint16], maxW, maxH: float32): ComP =
  ## `text` is NUL-terminated UTF-16 (see tickerlayout.toUtf16Z).
  let f = dwriteFactory()
  let hr = slot(f, 18, proc(t: ComP, s: pointer, n: uint32, fmt: ComP,
      w, h: float32, res: ptr ComP): Hr {.stdcall.})(
    f, unsafeAddr text[0], uint32(text.len - 1), fmt, maxW, maxH, addr result)
  if hr < 0: result = nil

proc metrics*(layout: ComP): TextMetrics =
  discard slot(layout, 60, proc(t: ComP, m: ptr TextMetrics): Hr {.stdcall.})(layout, addr result)

proc baseline*(layout: ComP): float32 =
  ## Distance from the top of the (single) line to its baseline.
  var lm: array[6, uint32]   # DWRITE_LINE_METRICS: length, trailing ws, newline, height, baseline, trimmed
  var n: uint32
  discard slot(layout, 59, proc(t: ComP, m: pointer, max: uint32, n: ptr uint32): Hr {.stdcall.})(
    layout, addr lm, 1, addr n)
  cast[float32](lm[4])

# ── device / swapchain / composition lifecycle ───────────────────────────────

proc color*(r, g, b: int, a: float32 = 1.0): ColorF =
  ColorF(r: r.float32 / 255, g: g.float32 / 255, b: b.float32 / 255, a: a)

proc releaseGpu*(g: var Gpu) =
  if g.frameWait != 0: discard CloseHandle(g.frameWait); g.frameWait = 0
  if g.dc != nil: setTarget(g.dc, nil)
  for b in g.brushes.mitems: release(b)
  release(g.bitmap); release(g.dcompVisual); release(g.dcompTarget)
  release(g.dcompDev); release(g.swap); release(g.dc); release(g.d2dDev)
  release(g.dxgiDev); release(g.d3d)
  g.w = 0; g.h = 0

proc bindTarget(gpu: var Gpu): bool =
  var surface: ComP
  let bufferResult = getBuffer(gpu.swap, 0, IidDxgiSurface, addr surface)
  if bufferResult < 0: gpuFail = (-1, bufferResult); return false
  var props = BitmapProps1(format: 87, alphaMode: 1, dpiX: 96, dpiY: 96,
                           options: 3)   # B8G8R8A8_UNORM, premultiplied, TARGET | CANNOT_DRAW
  let hr = slot(gpu.dc, 62, proc(t: ComP, s: ComP, p: ptr BitmapProps1,
      r: ptr ComP): Hr {.stdcall.})(gpu.dc, surface, addr props, addr gpu.bitmap)
  release(surface)
  if hr < 0: gpuFail = (-2, hr); return false
  setTarget(gpu.dc, gpu.bitmap)
  true

proc setBrushColors*(g: var Gpu, cols: array[Brush, ColorF]): bool =
  ## (Re)creates every brush with the given colours; the palette changed.
  for b in Brush:
    release(g.brushes[b])
    if createBrush(g.dc, cols[b], addr g.brushes[b]) < 0: return false
  true

proc initGpu*(g: var Gpu, hwnd: HWND, w, h: int32, cols: array[Brush, ColorF]): bool =
  ## Builds device, swapchain and the DirectComposition tree. False (with
  ## everything released again) on any failure.
  g.w = max(w, 1); g.h = max(h, 1)
  var hr = D3D11CreateDevice(nil, 1, nil, 0x20, nil, 0, 7, addr g.d3d, nil, nil)
  if hr < 0:   # no usable GPU: WARP software rasterizer
    hr = D3D11CreateDevice(nil, 5, nil, 0x20, nil, 0, 7, addr g.d3d, nil, nil)
  template check(e: Hr) =
    if e < 0: gpuFail = (instantiationInfo().line, e); releaseGpu(g); return false
  check hr
  check qi(g.d3d, IidDxgiDevice, addr g.dxgiDev)
  var props = CreationProps()
  check D2D1CreateDevice(g.dxgiDev, addr props, addr g.d2dDev)
  check slot(g.d2dDev, 4, proc(t: ComP, o: uint32, r: ptr ComP): Hr {.stdcall.})(
    g.d2dDev, 0, addr g.dc)
  slot(g.dc, 51, proc(t: ComP, x, y: float32) {.stdcall.})(g.dc, 96, 96)
  slot(g.dc, 34, proc(t: ComP, m: uint32) {.stdcall.})(g.dc, 2) # grayscale text AA

  var adapter, factory: ComP
  check slot(g.dxgiDev, 7, proc(t: ComP, r: ptr ComP): Hr {.stdcall.})(g.dxgiDev, addr adapter)
  var fiid = IidDxgiFactory2
  hr = slot(adapter, 6, proc(t: ComP, i: ptr Guid, r: ptr ComP): Hr {.stdcall.})(
    adapter, addr fiid, addr factory)
  release(adapter)
  check hr
  var desc = SwapDesc(width: g.w.uint32, height: g.h.uint32, format: 87,
                      sampleCount: 1, bufferUsage: 0x20, bufferCount: 2,
                      scaling: 0, swapEffect: 3, alphaMode: 1,
                      flags: FrameLatencyFlag)  # FLIP_SEQUENTIAL, premultiplied
  hr = slot(factory, 24, proc(t: ComP, dev: ComP, d: ptr SwapDesc, out2: pointer,
      r: ptr ComP): Hr {.stdcall.})(factory, g.d3d, addr desc, nil, addr g.swap)
  release(factory)
  check hr

  # Pace on the swapchain's waitable object with at most one frame queued:
  # a frame of latency less than Present(1,0) alone, and an even frame interval.
  var sc2: ComP
  if qi(g.swap, IidDxgiSwapChain2, addr sc2) >= 0:
    discard slot(sc2, 31, proc(t: ComP, n: uint32): Hr {.stdcall.})(sc2, 1)
    g.frameWait = slot(sc2, 33, proc(t: ComP): HANDLE {.stdcall.})(sc2)
    release(sc2)

  var diid = IidDCompDevice
  check DCompositionCreateDevice(g.dxgiDev, addr diid, addr g.dcompDev)
  check slot(g.dcompDev, 6, proc(t: ComP, h: HWND, top: int32, r: ptr ComP): Hr {.stdcall.})(
    g.dcompDev, hwnd, 1, addr g.dcompTarget)
  check slot(g.dcompDev, 7, proc(t: ComP, r: ptr ComP): Hr {.stdcall.})(g.dcompDev, addr g.dcompVisual)
  check slot(g.dcompVisual, 15, proc(t: ComP, c: ComP): Hr {.stdcall.})(g.dcompVisual, g.swap)
  check slot(g.dcompTarget, 3, proc(t: ComP, v: ComP): Hr {.stdcall.})(g.dcompTarget, g.dcompVisual)
  check slot(g.dcompDev, 3, proc(t: ComP): Hr {.stdcall.})(g.dcompDev)   # Commit

  if not bindTarget(g): releaseGpu(g); return false
  if not setBrushColors(g, cols): releaseGpu(g); return false
  true

proc resizeGpu*(g: var Gpu, w, h: int32): bool =
  let nw = max(w, 1); let nh = max(h, 1)
  if nw == g.w and nh == g.h: return true
  setTarget(g.dc, nil)
  release(g.bitmap)
  if resizeBuffers(g.swap, nw.uint32, nh.uint32) < 0: return false
  g.w = nw; g.h = nh
  bindTarget(g)

proc beginFrame*(g: Gpu) = beginDraw(g.dc)

proc endDrawFrame*(g: Gpu): Hr =
  ## Finishes drawing. Failing HRESULTs (DeviceRemoved/DeviceReset/RecreateTarget)
  ## mean: releaseGpu + re-init.
  endDraw(g.dc)

proc presentFrame*(g: Gpu): Hr =
  ## Vsync-paced present; blocks up to a frame, so call it without holding locks.
  present(g.swap, 1, 0)

proc waitFrame*(g: Gpu, ms: uint32) =
  ## Blocks until the swapchain can take the next frame (or `ms` pass).
  if g.frameWait != 0: discard WaitForSingleObject(g.frameWait, DWORD(ms))
