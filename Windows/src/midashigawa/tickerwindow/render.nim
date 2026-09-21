## Direct2D drawing of the ticker and the dedicated render thread that
## presents it through a DXGI flip-model swapchain (see gpu.nim). Present(1, 0)
## is itself the vsync pacing primitive -- no DwmFlush/UpdateLayeredWindow.

import std/[times, math, monotimes, locks, os]
import winim/lean
import ./state
import ./gpu
import ../tickerlayout
import ../theme

proc timeBeginPeriod(ms: uint32): uint32 {.stdcall, dynlib: "winmm.dll", importc.}
proc SHQueryUserNotificationState(state: ptr int32): int32 {.stdcall, dynlib: "shell32.dll", importc.}

proc rgb(c: int, a: float32 = 1.0): ColorF = color((c shr 16) and 0xFF, (c shr 8) and 0xFF, c and 0xFF, a)

proc paletteColors(p: Palette): array[Brush, ColorF] =
  [brNew: rgb(p.newColor), brOld: rgb(p.oldColor), brNormal: rgb(p.text),
   brAccent: rgb(p.accent), brHamBg: rgb(p.hamBg), brHamIcon: rgb(p.hamIcon),
   brLoad: rgb(p.loadColor)]

var gFullscreenChecked {.global.}: MonoTime
var gFullscreenBusy {.global.}: bool

proc fullscreenBusy(): bool =
  ## A fullscreen app/game (QUNS_BUSY or QUNS_RUNNING_D3D_FULL_SCREEN) is in
  ## front. Asked at most once a second.
  if getMonoTime() - gFullscreenChecked >= initDuration(seconds = 1):
    gFullscreenChecked = getMonoTime()
    var st: int32
    gFullscreenBusy = SHQueryUserNotificationState(addr st) >= 0 and (st == 2 or st == 3)
  gFullscreenBusy

# Render-thread only: DirectWrite layouts parallel to gState.segments (prefix,
# title), created on first use and reused every frame so scrolling never
# re-shapes text. Rebuilt whenever the segments, fonts or height change.
var gLayPfx {.global.}: seq[ComP]
var gLayTit {.global.}: seq[ComP]
var gLayFont {.global.}, gLaySeg {.global.}: int
var gLayH {.global.}: int32

proc dropLayouts() =
  for l in gLayPfx.mitems: release(l)
  for l in gLayTit.mitems: release(l)
  gLayPfx.setLen(0); gLayTit.setLen(0)

proc syncLayouts(s: TickerState) =
  if gLayFont != s.fontGen or gLaySeg != s.segGen or gLayH != s.winH or
     gLayPfx.len != s.segments.len:
    dropLayouts()
    gLayPfx.setLen(s.segments.len); gLayTit.setLen(s.segments.len)
    gLayFont = s.fontGen; gLaySeg = s.segGen; gLayH = s.winH

proc layoutAt(s: TickerState, i: int, bold: bool): ComP =
  let slot = if bold: addr gLayPfx[i] else: addr gLayTit[i]
  if slot[] == nil:
    let seg = unsafeAddr s.segments[i]
    slot[] = if bold: createLayout(s.dwFmtBold, seg.prefixW, 100000, s.winH.float32)
             else:    createLayout(s.dwFmt, seg.titleW, 100000, s.winH.float32)
  slot[]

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
  clear(dc, rgb(s.palette.bg, s.opacity.float32 / 255))

  if s.segments.len == 0:
    var lay = createLayout(s.dwFmtCenter, toUtf16Z("Loading headlines..."), W - pad * 2, H)
    if lay != nil:
      drawLayout(dc, pad, 0, lay, gp.brushes[brLoad])
      release(lay)
  else:
    pushClip(dc, pad, 0, W - pad, H)
    syncLayouts(s)
    let cutoff = oldCutoff(s)
    let dr = s.dotRadius.float32
    for copy in 0 .. 1:
      let baseX = pad + s.scrollXf.float32 + (copy * s.totalWidth).float32
      # first segment whose dot/text still reaches the left clip edge (binary search)
      let leftContent = int(floor(-s.scrollXf)) - copy * s.totalWidth
      for i in firstVisibleIndex(s.segments, leftContent - s.separatorW - s.dotRadius) ..< s.segments.len:
        let seg = unsafeAddr s.segments[i]
        if baseX + seg.startX.float32 > W: break                       # sorted: the rest is off-screen
        let otherBr = segAccentBrush(gp, s, seg[], cutoff)
        let titleBr = if seg.headline.isNew: gp.brushes[brNew] else: otherBr
        if seg.prefixText.len > 0:
          let lay = layoutAt(s, i, true)
          if lay != nil: drawLayout(dc, baseX + seg.startX.float32, 0, lay, otherBr)
        let lay = layoutAt(s, i, false)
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
  if gp.themeGen != gState.themeGen:
    if setBrushColors(gp, paletteColors(gState.palette)): gp.themeGen = gState.themeGen
  gp.beginFrame()
  drawTicker(gp, gState)
  result = gp.endDrawFrame()
  release(gSegLock)
  # Present blocks until vsync: never hold gSegLock across it (the UI thread takes it).
  if result >= 0: result = gp.presentFrame()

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
    discard timeBeginPeriod(1)   # Sleep() granularity for the FPS cap
    while gRenderRunning:
      if gp.dc == nil:
        acquire(gSegLock)
        let ok = initGpu(gp, hwnd, gState.winW, gState.winH, paletteColors(gState.palette))
        gp.themeGen = gState.themeGen
        release(gSegLock)
        if not ok:
          logError("initGpu failed at line " & $gpuFail.line & " hr=" & $gpuFail.hr)
          sleep(500)   # retry: e.g. GPU driver still resetting
          continue
        lastTick = getMonoTime()
      if gRenderPaused or (gState.pauseOnFullscreen and fullscreenBusy()):
        discard WaitForSingleObject(gRenderEvent, 1000)
        lastTick = getMonoTime()
        continue
      let animating = not gState.dragging and not gState.hoverPaused and
                      gState.totalWidth > 0
      if animating and gState.maxFps > 0:
        # ponytail: FPS cap by sleeping to the frame budget -- ~1 ms accurate, not a hard limiter
        let budgetMs = 1000 div max(gState.maxFps, 1)
        let sinceMs = int((getMonoTime() - lastTick).inMilliseconds)
        if sinceMs < budgetMs: sleep(budgetMs - sinceMs)
      if animating: gp.waitFrame(100)   # vsync pacing; timeout keeps the loop alive if DWM stalls
      let now     = getMonoTime()
      let elapsed = (now - lastTick).inNanoseconds.float / 1_000_000_000.0
      lastTick = now
      let hr = renderFrame(gp, if animating: elapsed else: 0.0)
      if hr == DeviceRemoved or hr == DeviceReset or hr == RecreateTarget:
        logError("device lost (hr=" & $hr & "), rebuilding GPU resources")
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
