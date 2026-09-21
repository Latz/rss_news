## Direct2D drawing of the ticker and the dedicated render thread that
## presents it through a DXGI flip-model swapchain (see gpu.nim). Present(1, 0)
## is itself the vsync pacing primitive -- no DwmFlush/UpdateLayeredWindow.

import std/[times, tables, monotimes, locks, os]
import winim/lean
import ./state
import ./gpu
import ../tickerlayout

const BgRgb = (r: 20, g: 20, b: 20)
const MaxCachedLayouts = 256

# Render-thread only: one DirectWrite layout per distinct (weight, text),
# reused every frame so scrolling never re-shapes text.
var gLayouts {.global.}: Table[string, ComP]
var gLayoutsGen {.global.}: int
var gLayoutsH {.global.}: int32

proc dropLayouts() =
  for l in gLayouts.mvalues: release(l)
  gLayouts.clear()

proc layoutFor(s: TickerState, bold: bool, text: string, w: seq[uint16]): ComP =
  if gLayoutsGen != s.fontGen or gLayoutsH != s.winH or gLayouts.len > MaxCachedLayouts:
    dropLayouts()
    gLayoutsGen = s.fontGen; gLayoutsH = s.winH
  let key = (if bold: "b" else: "r") & text
  if key in gLayouts: return gLayouts[key]
  result = createLayout(if bold: s.dwFmtBold else: s.dwFmt, w, 100000, s.winH.float32)
  gLayouts[key] = result

proc oldCutoff(s: TickerState): Time =
  getTime() - initDuration(seconds = s.oldAfterSeconds)

proc isOldSeg(s: TickerState, seg: Segment, cutoff: Time): bool {.inline.} =
  let ageTime = if s.useAddedDate: seg.headline.firstSeenTime
                else:              seg.headline.publishedTime
  s.oldAfterSeconds > 0 and not seg.headline.isNew and ageTime < cutoff

proc segAccentBrush(gp: Gpu, s: TickerState, seg: Segment, cutoff: Time): ComP =
  ## Never the "new" colour -- for the separator dot and feed-title prefix,
  ## which only ever look normal or old-dimmed.
  if isOldSeg(s, seg, cutoff): gp.brushes[brOld] else: gp.brushes[brNormal]

proc drawTicker(gp: Gpu, s: TickerState) =
  if s.dwFmt == nil: return
  let dc = gp.dc
  let W = s.winW.float32; let H = s.winH.float32
  let pad = HorizPadPx.float32
  clear(dc, color(BgRgb.r, BgRgb.g, BgRgb.b, s.opacity.float32 / 255))

  if s.segments.len == 0:
    var lay = createLayout(s.dwFmtCenter, toUtf16Z("Loading headlines..."), W - pad * 2, H)
    if lay != nil:
      drawLayout(dc, pad, 0, lay, gp.brushes[brLoad])
      release(lay)
  else:
    pushClip(dc, pad, 0, W - pad, H)
    let cutoff = oldCutoff(s)
    let dr = s.dotRadius.float32
    for copy in 0 .. 1:
      let baseX = pad + s.scrollXf.float32 + (copy * s.totalWidth).float32
      for seg in s.segments:
        if baseX + seg.startX.float32 > W: break                       # sorted: the rest is off-screen
        if baseX + (seg.endX + s.separatorW).float32 < 0: continue
        let otherBr = segAccentBrush(gp, s, seg, cutoff)
        let titleBr = if seg.headline.isNew: gp.brushes[brNew] else: otherBr
        if seg.prefixText.len > 0:
          let lay = layoutFor(s, true, seg.prefixText, seg.prefixW)
          if lay != nil: drawLayout(dc, baseX + seg.startX.float32, 0, lay, otherBr)
        let lay = layoutFor(s, false, seg.displayTitle, seg.titleW)
        if lay != nil: drawLayout(dc, baseX + seg.prefixEndX.float32, 0, lay, titleBr)
        fillEllipse(dc, baseX + seg.endX.float32 + s.separatorW.float32 / 2, s.dotCy, dr, dr, otherBr)
        if s.hoveredKey.len > 0 and seg.key == s.hoveredKey:
          if seg.prefixText.len > 0:
            fillRect(dc, baseX + seg.startX.float32, H - 2,
                     baseX + seg.startX.float32 + seg.prefixWidth, H - 1, otherBr)
          fillRect(dc, baseX + seg.prefixEndX.float32, H - 2,
                   baseX + seg.prefixEndX.float32 + seg.titleWidth, H - 1, titleBr)
    popClip(dc)

  if s.dragging:
    let bw = BorderWidthPx.float32
    let a = gp.brushes[brAccent]
    fillRect(dc, 0, 0, W, bw, a); fillRect(dc, 0, H - bw, W, H, a)
    fillRect(dc, 0, 0, bw, H, a); fillRect(dc, W - bw, 0, W, H, a)

  if s.hovering and s.segments.len > 0:
    fillRect(dc, 0, 0, H, H, gp.brushes[brHamBg])
    let lw  = H * 0.5
    let gap = H * 0.22
    for off in [-gap, 0'f32, gap]:
      fillRect(dc, H / 2 - lw / 2, H / 2 + off - 1, H / 2 + lw / 2, H / 2 + off + 1,
               gp.brushes[brHamIcon])

proc renderFrame(gp: var Gpu, advanceSecs: float): Hr =
  ## One frame: advance the scroll, draw, present. Holds gSegLock while
  ## drawing so segments/fonts/size can't change underneath.
  acquire(gSegLock)
  # Scroll advances under the lock so setHeadlines' reset to 0 can't be lost.
  if advanceSecs > 0 and gState.totalWidth > 0:
    gState.scrollXf -= gState.pxPerSec * advanceSecs
    if gState.scrollXf <= -gState.totalWidth.float:
      gState.scrollXf += gState.totalWidth.float
  if not resizeGpu(gp, gState.winW, gState.winH):
    release(gSegLock)
    return DeviceReset   # swapchain unusable: rebuild everything
  gp.beginFrame()
  drawTicker(gp, gState)
  result = gp.endFrame()
  release(gSegLock)

proc healStuckInput(hwnd: HWND) =
  ## Safety net: hover/drag state is driven by mouse messages that a modal
  ## move loop or a lost WM_MOUSELEAVE can swallow, which would freeze the
  ## scroll for good. While idle, check the real cursor/button state and have
  ## the UI thread run its normal "mouse left" / "drag ended" handling.
  var pt: POINT
  var rc: RECT
  if GetCursorPos(addr pt) == 0 or GetWindowRect(hwnd, addr rc) == 0: return
  if (gState.hovering or gState.hoverPaused) and PtInRect(addr rc, pt) == 0:
    discard PostMessageW(hwnd, WM_MOUSELEAVE, 0, 0)
  if gState.dragging and (GetAsyncKeyState(VK_LBUTTON) and 0x8000) == 0:
    discard PostMessageW(hwnd, WM_EXITSIZEMOVE, 0, 0)

proc renderLoop*(hwnd: HWND) {.thread.} =
  {.cast(gcsafe).}:
    var gp: Gpu
    var lastTick = getMonoTime()
    while gRenderRunning:
      if gp.dc == nil:
        acquire(gSegLock)
        let ok = initGpu(gp, hwnd, gState.winW, gState.winH)
        release(gSegLock)
        if not ok:
          diagLog("initGpu failed at line " & $gpuFail.line & " hr=" & $gpuFail.hr)
          sleep(500)   # retry: e.g. GPU driver still resetting
          continue
        lastTick = getMonoTime()
      let animating = not gState.dragging and not gState.hoverPaused and
                      gState.totalWidth > 0
      let now     = getMonoTime()
      let elapsed = (now - lastTick).inNanoseconds.float / 1_000_000_000.0
      lastTick = now
      let hr = renderFrame(gp, if animating: elapsed else: 0.0)
      if hr == DeviceRemoved or hr == DeviceReset or hr == RecreateTarget:
        diagLog("device lost (hr=" & $hr & "), rebuilding GPU resources")
        releaseGpu(gp)
        continue
      if hr < 0 or hr == Occluded:
        sleep(16)   # not presentable right now (display off, RDP...): don't spin
      if not animating:
        # Nothing moves: idle until requestRender() or a 1 s tick (age dimming).
        healStuckInput(hwnd)
        discard WaitForSingleObject(gRenderEvent, 1000)
        lastTick = getMonoTime()
    releaseGpu(gp)
    dropLayouts()
