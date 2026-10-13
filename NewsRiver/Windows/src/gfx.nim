## Direct2D/DirectWrite drawing for common/src/app.nim: the immediate-mode primitives it calls, the fonts and the
## render target of the window. The window code creates the factories/fonts and calls `createTarget`, `gfxResize`.
import winim/lean
import d2d except rgb, rect
import uitypes, platform

var
  d2dF*, dwF*, rt, brush: Com
  fonts*: array[FontId, Com]
  gScale* = 1'f32
  gMica* = false
  wbuf: array[2048, uint16]

proc toD(c: Color): D2DColor = D2DColor(r: c.r, g: c.g, b: c.b, a: c.a)
proc toR(r: Box): D2DRect = D2DRect(left: r.left, top: r.top, right: r.right, bottom: r.bottom)

proc hasTarget*(): bool = rt != nil

proc createTarget*(): tuple[ok: bool, w, h: float32] =
  ## (Re)creates the render target for the window; w/h in logical pixels.
  var rc: RECT
  GetClientRect(gHwnd, addr rc)
  rt = createHwndRenderTarget(d2dF, gHwnd, uint32(max(1, rc.right)), uint32(max(1, rc.bottom)), 96 * gScale, gMica)
  if rt == nil: return
  brush = createBrush(rt, d2d.rgb(0xFFFFFF))
  rt.setTextAA(if gMica: 2 else: 0)   # ClearType needs an opaque target
  (true, float32(rc.right) / gScale, float32(rc.bottom) / gScale)

proc gfxResize*(pxW, pxH: int) = rt.resize(uint32(max(1, pxW)), uint32(max(1, pxH)))
proc gfxSetDpi*() = rt.setDpi(96 * gScale)

proc beginFrame*(bg: Color): bool =
  if rt == nil and not createTarget().ok: return false
  rt.beginDraw()
  rt.clear(toD(bg))
  true

proc endFrame*(): bool =
  ## False: the target was lost (device reset); it is recreated by the next frame.
  if rt.endDraw() == D2DERR_RECREATE_TARGET:
    release(brush)
    release(rt)
    brush = nil
    rt = nil
    return false
  true

proc drawText*(s: string, font: FontId, r: Box, c: Color) =
  if s.len == 0: return
  let n = MultiByteToWideChar(CP_UTF8, 0, s.cstring, int32(s.len), cast[LPWSTR](addr wbuf[0]), 2047)
  if n <= 0: return
  brush.setColor(toD(c))
  drawTextW(rt, addr wbuf[0], uint32(n), fonts[font], toR(r), brush)

proc fill*(r: Box, rad: float32, c: Color) =
  brush.setColor(toD(c))
  if rad > 0: rt.fillRound(toR(r), rad, brush) else: rt.fillRect(toR(r), brush)

proc stroke*(r: Box, rad, width: float32, c: Color) =
  brush.setColor(toD(c))
  rt.strokeRound(toR(r), rad, width, brush)

proc pushClip*(r: Box) = rt.pushClip(toR(r))
proc popClip*() = rt.popClip()

proc initFonts*() {.thread.} =
  ## DirectWrite's first factory creation enumerates system fonts (~100 ms); the window code runs this on a thread while
  ## the main thread creates the window and the Direct2D target. Only raw COM pointers are shared.
  {.cast(gcsafe).}:
    dwF = createDWriteFactory()
    if dwF == nil: return
    fonts[fnTitle] = dwF.createTextFormat("Segoe UI", 14, weightSemiBold, alignLeading)
    fonts[fnTitleRead] = dwF.createTextFormat("Segoe UI", 14, weightRegular, alignLeading)
    fonts[fnBody] = dwF.createTextFormat("Segoe UI", 12, weightRegular, alignLeading)
    fonts[fnMeta] = dwF.createTextFormat("Segoe UI", 11.5, weightRegular, alignLeading, wrap = false)
    fonts[fnMetaR] = dwF.createTextFormat("Segoe UI", 11.5, weightRegular, alignTrailing, wrap = false)
    fonts[fnHead] = dwF.createTextFormat("Segoe UI", 15, weightSemiBold, alignLeading, wrap = false)
    fonts[fnBrand] = dwF.createTextFormat("Segoe UI", 17, weightBold, alignLeading, wrap = false)
    fonts[fnIcon] = dwF.createTextFormat("Segoe UI Symbol", 14, weightRegular, alignCenter, wrap = false)
    fonts[fnCenter] = dwF.createTextFormat("Segoe UI", 13, weightRegular, alignCenter)
    fonts[fnPill] = dwF.createTextFormat("Segoe UI", 10.5, weightRegular, alignCenter, wrap = false)
