## Direct2D drawing of the ticker and the dedicated render thread that
## presents it through a DXGI flip-model swapchain (see gpu.nim). Present(1, 0)
## is itself the vsync pacing primitive -- no DwmFlush/UpdateLayeredWindow.

import std/[times, math, monotimes, locks, os]
import winim/lean
import ./state
import ./gpu
import ../tickerlayout
import ../theme

proc timeBeginPeriod(milliseconds: uint32): uint32 {.stdcall, dynlib: "winmm.dll", importc.}
proc SHQueryUserNotificationState(state: ptr int32): int32 {.stdcall, dynlib: "shell32.dll", importc.}


proc paletteColors(palette: Palette): array[Brush, ColorF] =
  [brNew: rgbColor(palette.newColor), brOld: rgbColor(palette.oldColor), brNormal: rgbColor(palette.text),
   brAccent: rgbColor(palette.accent), brHamBg: rgbColor(palette.hamBg), brHamIcon: rgbColor(palette.hamIcon),
   brLoad: rgbColor(palette.loadColor), brHighlight: rgbColor(palette.highlightColor)]

var gFullscreenChecked {.global.}: MonoTime
var gFullscreenBusy {.global.}: bool

proc fullscreenBusy(): bool =
  ## A fullscreen app/game (QUNS_BUSY or QUNS_RUNNING_D3D_FULL_SCREEN) is in
  ## front. Asked at most once a second.
  if getMonoTime() - gFullscreenChecked >= initDuration(seconds = 1):
    gFullscreenChecked = getMonoTime()
    var notificationState: int32
    gFullscreenBusy = SHQueryUserNotificationState(addr notificationState) >= 0 and (notificationState == 2 or notificationState == 3)
  gFullscreenBusy

# Render-thread only: DirectWrite layouts parallel to gState.segments (prefix,
# title), created on first use and reused every frame so scrolling never
# re-shapes text. Rebuilt whenever the segments, fonts or height change.
var gLayPfx {.global.}: seq[ComP]
var gLayTit {.global.}: seq[ComP]
var gLayFont {.global.}, gLaySeg {.global.}: int
var gLayH {.global.}: int32

proc dropLayouts() =
  for layout in gLayPfx.mitems: release(layout)
  for layout in gLayTit.mitems: release(layout)
  gLayPfx.setLen(0); gLayTit.setLen(0)

proc syncLayouts(state: TickerState) =
  if gLayFont != state.fontGen or gLaySeg != state.segGen or gLayH != state.winH or
     gLayPfx.len != state.segments.len:
    dropLayouts()
    gLayPfx.setLen(state.segments.len); gLayTit.setLen(state.segments.len)
    gLayFont = state.fontGen; gLaySeg = state.segGen; gLayH = state.winH

proc layoutAt(state: TickerState, i: int, bold: bool): ComP =
  let slot = if bold: addr gLayPfx[i] else: addr gLayTit[i]
  if slot[] == nil:
    let seg = unsafeAddr state.segments[i]
    slot[] = if bold: createLayout(state.dwFmtBold, seg.prefixW, 100000, state.winH.float32)
             else:    createLayout(state.dwFmt, seg.titleW, 100000, state.winH.float32)
  slot[]

proc oldCutoff(state: TickerState): Time =
  getTime() - initDuration(seconds = state.oldAfterSeconds)

proc isOldSeg(state: TickerState, seg: Segment, cutoff: Time): bool {.inline.} =
  let ageTime = if state.useAddedDate: seg.headline.firstSeenTime
                else:              seg.headline.publishedTime
  state.oldAfterSeconds > 0 and not seg.headline.isNew and ageTime < cutoff

proc segAccentBrush(gpu: Gpu, state: TickerState, seg: Segment, cutoff: Time): ComP =
  ## Never the "new" colour -- for the separator dot and feed-title prefix,
  ## which only ever look normal or old-dimmed.
  if isOldSeg(state, seg, cutoff): gpu.brushes[brOld] else: gpu.brushes[brNormal]

proc drawTicker(gpu: Gpu, state: TickerState) =
  if state.dwFmt == nil: return
  let deviceContext = gpu.deviceContext
  let W = state.winW.float32; let H = state.winH.float32
  let pad = HorizPadPx.float32
  clear(deviceContext, rgbColor(state.palette.bg, state.opacity.float32 / 255))

  if state.segments.len == 0:
    let emptyText =
      if state.enabledFeedCount == 0: (if state.textNoFeeds.len > 0: state.textNoFeeds else: "No feeds configured. Add one in Settings.")
      elif not state.everDisplayed: (if state.textLoading.len > 0: state.textLoading else: "Loading feeds...")
      else: (if state.textNoHeadlines.len > 0: state.textNoHeadlines else: "No headlines available. Check your feeds in Settings.")
    var emptyLayout = createLayout(state.dwFmtCenter, toUtf16Z(emptyText), W - pad * 2, H)
    if emptyLayout != nil:
      drawLayout(deviceContext, pad, 0, emptyLayout, gpu.brushes[brLoad])
      release(emptyLayout)
  else:
    pushClip(deviceContext, pad, 0, W - pad, H)
    syncLayouts(state)
    let cutoff = oldCutoff(state)
    let dotRadiusF = state.dotRadius.float32
    for copy in 0 .. 1:
      let baseX = pad + state.scrollXf.float32 + (copy * state.totalWidth).float32
      # first segment whose dot/text still reaches the left clip edge (binary search)
      let leftContent = int(floor(-state.scrollXf)) - copy * state.totalWidth
      for i in firstVisibleIndex(state.segments, leftContent - state.separatorW - state.dotRadius) ..< state.segments.len:
        let seg = unsafeAddr state.segments[i]
        if baseX + seg.startX.float32 > W: break                       # sorted: the rest is off-screen
        let otherBr = segAccentBrush(gpu, state, seg[], cutoff)
        let titleBr = if seg.headline.isHighlighted: gpu.brushes[brHighlight]
                      elif seg.headline.isNew: gpu.brushes[brNew]
                      else: otherBr
        if seg.prefixText.len > 0:
          let prefixLayout = layoutAt(state, i, true)
          if prefixLayout != nil: drawLayout(deviceContext, baseX + seg.startX.float32, 0, prefixLayout, otherBr)
        let titleLayout = layoutAt(state, i, false)
        if titleLayout != nil: drawLayout(deviceContext, baseX + seg.prefixEndX.float32, 0, titleLayout, titleBr)
        fillEllipse(deviceContext, baseX + seg.endX.float32 + state.separatorW.float32 / 2, state.dotCy, dotRadiusF, dotRadiusF, otherBr)
        if state.hoveredKey.len > 0 and seg.key == state.hoveredKey:
          if seg.prefixText.len > 0:
            fillRect(deviceContext, baseX + seg.startX.float32, H - 2,
                     baseX + seg.startX.float32 + seg.prefixWidth, H - 1, otherBr)
          fillRect(deviceContext, baseX + seg.prefixEndX.float32, H - 2,
                   baseX + seg.prefixEndX.float32 + seg.titleWidth, H - 1, titleBr)
    popClip(deviceContext)

  if state.dragging:
    let borderWidth = BorderWidthPx.float32
    let accentBrush = gpu.brushes[brAccent]
    fillRect(deviceContext, 0, 0, W, borderWidth, accentBrush); fillRect(deviceContext, 0, H - borderWidth, W, H, accentBrush)
    fillRect(deviceContext, 0, 0, borderWidth, H, accentBrush); fillRect(deviceContext, W - borderWidth, 0, W, H, accentBrush)

  if state.hovering:
    # Resize-handle hint: the left edge already gets this tint from the
    # hamburger square below (it's wider than the resize zone); the right
    # edge has no other indicator, so it gets its own strip.
    fillRect(deviceContext, W - ResizeBorderPx.float32, 0, W, H, gpu.brushes[brHamBg])
    if state.segments.len > 0:
      fillRect(deviceContext, 0, 0, H, H, gpu.brushes[brHamBg])
      let iconLineWidth = H * 0.5
      let iconLineGap = H * 0.22
      for off in [-iconLineGap, 0'f32, iconLineGap]:
        fillRect(deviceContext, H / 2 - iconLineWidth / 2, H / 2 + off - 1, H / 2 + iconLineWidth / 2, H / 2 + off + 1,
                 gpu.brushes[brHamIcon])

proc renderFrame(gpu: var Gpu, advanceSecs: float): Hr =
  ## One frame: advance the scroll, draw, present. Holds gSegLock while
  ## drawing so segments/fonts/size can't change underneath.
  acquire(gSegLock)
  # Scroll advances under the lock so setHeadlines' reset to 0 can't be lost.
  if advanceSecs > 0 and gState.totalWidth > 0:
    gState.scrollXf -= gState.pxPerSec * advanceSecs
    if gState.scrollXf <= -gState.totalWidth.float:
      gState.scrollXf += gState.totalWidth.float
  if not resizeGpu(gpu, gState.winW, gState.winH):
    release(gSegLock)
    return DeviceReset   # swapchain unusable: rebuild everything
  if gpu.themeGen != gState.themeGen:
    if setBrushColors(gpu, paletteColors(gState.palette)): gpu.themeGen = gState.themeGen
  gpu.beginFrame()
  drawTicker(gpu, gState)
  result = gpu.endDrawFrame()
  release(gSegLock)
  # Present blocks until vsync: never hold gSegLock across it (the UI thread takes it).
  if result >= 0: result = gpu.presentFrame()

proc healStuckInput(hwnd: HWND) =
  ## Safety net: hover/drag state is driven by mouse messages that a modal
  ## move loop or a lost WM_MOUSELEAVE can swallow, which would freeze the
  ## scroll for good. While idle, check the real cursor/button state and have
  ## the UI thread run its normal "mouse left" / "drag ended" handling.
  var cursorPos: POINT
  var windowRect: RECT
  if GetCursorPos(addr cursorPos) == 0 or GetWindowRect(hwnd, addr windowRect) == 0: return
  if (gState.hovering or gState.hoverPaused) and PtInRect(addr windowRect, cursorPos) == 0:
    discard PostMessageW(hwnd, WM_MOUSELEAVE, 0, 0)
  if gState.dragging and (GetAsyncKeyState(VK_LBUTTON) and 0x8000) == 0:
    discard PostMessageW(hwnd, WM_EXITSIZEMOVE, 0, 0)

proc renderLoop*(hwnd: HWND) {.thread.} =
  {.cast(gcsafe).}:
    var gpu: Gpu
    var lastTick = getMonoTime()
    discard timeBeginPeriod(1)   # Sleep() granularity for the FPS cap
    while gRenderRunning:
      if gpu.deviceContext == nil:
        acquire(gSegLock)
        let gpuInitialized = initGpu(gpu, hwnd, gState.winW, gState.winH, paletteColors(gState.palette))
        gpu.themeGen = gState.themeGen
        release(gSegLock)
        if not gpuInitialized:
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
      if animating: gpu.waitFrame(100)   # vsync pacing; timeout keeps the loop alive if DWM stalls
      let now = getMonoTime()
      # Capped: a stalled frame (GC pause, DWM hiccup, disk I/O, alt-tab, ...)
      # must cost a brief pause, not a scroll teleport proportional to the stall.
      let elapsed = min((now - lastTick).inNanoseconds.float / 1_000_000_000.0, 0.1)
      lastTick = now
      let renderResult = renderFrame(gpu, if animating: elapsed else: 0.0)
      if renderResult == DeviceRemoved or renderResult == DeviceReset or renderResult == RecreateTarget:
        logError("device lost (hr=" & $renderResult & "), rebuilding GPU resources")
        releaseGpu(gpu)
        continue
      if renderResult < 0 or renderResult == Occluded:
        sleep(16)   # not presentable right now (display off, RDP...): don't spin
      if not animating:
        # Nothing moves: idle until requestRender() or a 1 s tick (age dimming).
        healStuckInput(hwnd)
        discard WaitForSingleObject(gRenderEvent, 1000)
        lastTick = getMonoTime()
    releaseGpu(gpu)
    dropLayouts()
    reset(gLayPfx); reset(gLayTit)   # free these buffers on this thread; they would dangle after it exits
