## GDI+ rasterization (brushes, DIB, the pixel strip) and the dedicated
## render thread that presents it via UpdateLayeredWindow.

import std/[times, math, monotimes, locks, os]
import winim/lean
import winim/inc/gdiplus
import ./state
import ../tickerlayout

proc DwmFlush(): HRESULT {.stdcall, dynlib: "dwmapi.dll", importc.}

# ── GDI+ drawing ──────────────────────────────────────────────────────────────

proc solidBrush(color: ARGB): ptr GpBrush =
  var b: ptr GpSolidFill
  discard GdipCreateSolidFill(color, addr b)
  cast[ptr GpBrush](b)

proc freeBrushes*(s: var TickerState) =
  template del(b: untyped) =
    if b != nil: discard GdipDeleteBrush(b); b = nil
  del s.brNew; del s.brOld; del s.brNormal; del s.brBg
  del s.brAccent; del s.brHamBg; del s.brHamIcon; del s.brLoad

proc buildBrushes*(s: var TickerState) =
  freeBrushes(s)
  s.brNew     = solidBrush(argb(255, 100, 100))
  s.brOld     = solidBrush(argb(130, 130, 130))
  s.brNormal  = solidBrush(argb(240, 240, 240))
  s.brBg      = solidBrush(cast[ARGB](BgColor))
  s.brAccent  = solidBrush(argb(64,  156, 255))
  s.brHamBg   = solidBrush(argb(30,  30,  30))
  s.brHamIcon = solidBrush(argb(220, 220, 220))
  s.brLoad    = solidBrush(argb(200, 200, 200))

proc freeDib*(s: var TickerState) =
  if s.dibDC == HDC(0): return
  if s.dibG != nil: discard GdipDeleteGraphics(s.dibG); s.dibG = nil
  discard SelectObject(s.dibDC, s.dibOld)
  discard DeleteObject(cast[HGDIOBJ](s.dibBmp))
  discard DeleteDC(s.dibDC)
  s.dibDC = HDC(0); s.dibBmp = HBITMAP(0); s.dibW = 0; s.dibH = 0; s.dibBits = nil

proc ensureDib(s: var TickerState) =
  if s.dibDC != HDC(0) and s.dibW == s.winW and s.dibH == s.winH: return
  freeDib(s)
  let screenDC = GetDC(HWND(0))
  s.dibDC = CreateCompatibleDC(screenDC)
  var bmi: BITMAPINFO
  zeroMem(addr bmi, sizeof(bmi))
  bmi.bmiHeader.biSize        = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth       = s.winW
  bmi.bmiHeader.biHeight      = -s.winH
  bmi.bmiHeader.biPlanes      = 1
  bmi.bmiHeader.biBitCount    = 32
  bmi.bmiHeader.biCompression = BI_RGB
  var bits: pointer
  s.dibBmp = CreateDIBSection(screenDC, addr bmi, DIB_RGB_COLORS,
                               addr bits, HANDLE(0), DWORD(0))
  s.dibOld = SelectObject(s.dibDC, s.dibBmp)
  discard ReleaseDC(HWND(0), screenDC)
  discard GdipCreateFromHDC(s.dibDC, addr s.dibG)
  discard GdipSetTextRenderingHint(s.dibG, textRenderingHintAntiAliasGridFit)
  discard GdipSetSmoothingMode(s.dibG, smoothingModeAntiAlias)
  s.dibBits = bits
  s.dibW = s.winW; s.dibH = s.winH

proc oldCutoff(s: TickerState): Time =
  getTime() - initDuration(seconds = s.oldAfterSeconds)

proc isOldSeg(s: TickerState, seg: Segment, cutoff: Time): bool {.inline.} =
  let ageTime = if s.useAddedDate: seg.headline.firstSeenTime
                else:              seg.headline.publishedTime
  s.oldAfterSeconds > 0 and not seg.headline.isNew and ageTime < cutoff

proc segAccentBrush(s: TickerState, seg: Segment, cutoff: Time): ptr GpBrush =
  ## Like segBrush but never returns the "new" brush -- for the separator dot
  ## and feed-title prefix, which should only ever look normal or old-dimmed.
  if isOldSeg(s, seg, cutoff): s.brOld
  else: s.brNormal

proc segBrush(s: TickerState, seg: Segment, cutoff: Time): ptr GpBrush =
  if seg.headline.isNew: s.brNew
  else: segAccentBrush(s, seg, cutoff)

proc countOld(s: TickerState, segs: seq[Segment]): int =
  let cutoff = oldCutoff(s)
  for seg in segs:
    if isOldSeg(s, seg, cutoff): inc result

proc buildStrip*(s: TickerState, segs: seq[Segment], total, H: int):
               tuple[pixels: seq[uint32], oldCount: int] =
  ## UI thread: rasterizes every segment (text + separator dot) into a strip,
  ## via StripTileW-wide DIB tiles so no GDI surface gets huge. Uses private
  ## clones of the GDI+ objects: the render thread keeps drawing with the
  ## originals meanwhile, and GDI+ objects must not be shared across threads.
  result.pixels = newSeq[uint32](total * H)
  let tileW = min(StripTileW, total)

  var font, boldFont: ptr GpFont
  var fmt: ptr GpStringFormat
  var bBg, bNew, bOld, bNormal: ptr GpBrush
  acquire(gSegLock)
  discard GdipCloneFont(s.gpFont, addr font)
  discard GdipCloneFont(s.gpBoldFont, addr boldFont)
  discard GdipCloneStringFormat(s.gpFmt, addr fmt)
  discard GdipCloneBrush(s.brBg, addr bBg)
  discard GdipCloneBrush(s.brNew, addr bNew)
  discard GdipCloneBrush(s.brOld, addr bOld)
  discard GdipCloneBrush(s.brNormal, addr bNormal)
  release(gSegLock)

  let screenDC = GetDC(HWND(0))
  let tileDC   = CreateCompatibleDC(screenDC)
  var bmi: BITMAPINFO
  bmi.bmiHeader.biSize        = DWORD(sizeof(BITMAPINFOHEADER))
  bmi.bmiHeader.biWidth       = tileW.int32
  bmi.bmiHeader.biHeight      = -H.int32
  bmi.bmiHeader.biPlanes      = 1
  bmi.bmiHeader.biBitCount    = 32
  bmi.bmiHeader.biCompression = BI_RGB
  var bits: pointer
  let tileBmp = CreateDIBSection(screenDC, addr bmi, DIB_RGB_COLORS,
                                  addr bits, HANDLE(0), DWORD(0))
  discard ReleaseDC(HWND(0), screenDC)
  let oldBmp = SelectObject(tileDC, tileBmp)
  var g: ptr GpGraphics
  discard GdipCreateFromHDC(tileDC, addr g)
  discard GdipSetTextRenderingHint(g, textRenderingHintAntiAlias)
  discard GdipSetSmoothingMode(g, smoothingModeAntiAlias)

  let cutoff = oldCutoff(s)
  let Hf     = REAL(H)
  let dr     = REAL(s.dotRadius)
  let src    = cast[ptr UncheckedArray[uint32]](bits)
  var tileX  = 0
  while tileX < total:
    let tw = min(tileW, total - tileX)
    discard GdipFillRectangle(g, bBg, 0, 0, REAL(tileW), Hf)
    # glyphs can overhang their measured box a little, so widen the tile's range by H
    for i in firstVisibleIndex(segs, tileX - H - s.separatorW) ..< segs.len:
      let seg = unsafeAddr segs[i]
      if seg.startX - H >= tileX + tw: break
      let old     = isOldSeg(s, seg[], cutoff)
      let otherBr = if old: bOld else: bNormal
      let titleBr = if seg.headline.isNew: bNew else: otherBr
      if seg.prefixText.len > 0:
        var rp = GpRectF(X: REAL(seg.startX - tileX), Y: 0, Width: 100000, Height: Hf)
        discard GdipDrawString(g, cast[LPWSTR](unsafeAddr seg.prefixW[0]), -1,
                               boldFont, addr rp, fmt, otherBr)
      var rt = GpRectF(X: REAL(seg.prefixEndX - tileX), Y: 0, Width: 100000, Height: Hf)
      discard GdipDrawString(g, cast[LPWSTR](unsafeAddr seg.titleW[0]), -1,
                             font, addr rt, fmt, titleBr)
      let dotCx = REAL(seg.endX - tileX) + REAL(s.separatorW) / 2
      discard GdipFillEllipse(g, otherBr, dotCx - dr, Hf / 2 - dr, dr * 2, dr * 2)
    discard GdiFlush()
    for y in 0 ..< H:
      copyMem(addr result.pixels[y * total + tileX], addr src[y * tileW], tw * sizeof(uint32))
    tileX += tw

  discard GdipDeleteGraphics(g)
  discard SelectObject(tileDC, oldBmp)
  discard DeleteObject(cast[HGDIOBJ](tileBmp))
  discard DeleteDC(tileDC)
  discard GdipDeleteFont(font)
  discard GdipDeleteFont(boldFont)
  discard GdipDeleteStringFormat(fmt)
  for b in [bBg, bNew, bOld, bNormal]: discard GdipDeleteBrush(b)
  result.oldCount = countOld(s, segs)

proc checkStrip*(s: var TickerState) =
  ## Render thread (under gSegLock): when the strip no longer matches -- the
  ## window height changed, or a headline aged into the dimmed state -- ask
  ## the UI thread to rebuild it instead of rasterizing here and dropping frames.
  if gStripStalePosted or s.hwnd == HWND(0): return
  var stale = gStripW != s.totalWidth or gStripH != s.dibH.int
  if not stale and s.oldAfterSeconds > 0 and
     getMonoTime() - gStripChecked >= initDuration(seconds = 1):
    gStripChecked = getMonoTime()
    stale = countOld(s, s.segments) != gStripOldCount
  if stale:
    gStripStalePosted = true
    discard PostMessageW(s.hwnd, WM_STRIPSTALE, 0, 0)

proc blitStrip(s: TickerState) =
  ## Writes the background and the visible, wrapped strip section straight
  ## into the window DIB at the fractional scroll offset.
  discard GdiFlush()   # pending GDI+ output from the previous frame must land first
  let W   = s.dibW.int
  let H   = s.dibH.int
  let dst = cast[ptr UncheckedArray[uint32]](s.dibBits)
  for i in 0 ..< W * H: dst[i] = BgColor
  let visW = W - 2 * HorizPadPx
  if visW <= 0 or gStripW <= 0: return
  let c0     = -s.scrollXf
  let col    = floor(c0)
  let weight = uint32((c0 - col) * 256.0)
  let src    = cast[ptr UncheckedArray[uint32]](addr gStrip[0])
  for y in 0 ..< min(H, gStripH):
    resampleRow(cast[ptr UncheckedArray[uint32]](addr src[y * gStripW]), gStripW,
                cast[ptr UncheckedArray[uint32]](addr dst[y * W + HorizPadPx]), visW,
                col.int, weight)

proc drawTicker(g: ptr GpGraphics, s: var TickerState) =
  if s.gpFont == nil or s.gpFmt == nil: return
  let W = s.winW.float32; let H = s.winH.float32

  template dragBorder() =
    if s.dragging:
      let bw = REAL(BorderWidthPx)
      discard GdipFillRectangle(g, s.brAccent, 0, 0, W, bw)
      discard GdipFillRectangle(g, s.brAccent, 0, H-bw, W, bw)
      discard GdipFillRectangle(g, s.brAccent, 0, 0, bw, H)
      discard GdipFillRectangle(g, s.brAccent, W-bw, 0, bw, H)

  if s.segments.len == 0:
    discard GdipFillRectangle(g, s.brBg, 0, 0, W, H)
    dragBorder()
    var r = GpRectF(X: REAL(HorizPadPx), Y: 0, Width: W - REAL(HorizPadPx*2), Height: H)
    let ws = +$"Loading headlines..."; let wl: LPWSTR = ws
    discard GdipDrawString(g, wl, -1, s.gpFont, addr r, s.gpFmtCenter, s.brLoad)
    return

  checkStrip(s)
  blitStrip(s)

  if s.hoveredKey.len > 0:
    # the underline stays an overlay so hovering never re-rasterizes the strip
    discard GdipSetClipRect(g, REAL(HorizPadPx), 0,
                             W - REAL(HorizPadPx*2), H, combineModeReplace)
    let cutoff = oldCutoff(s)
    for i in 0 ..< s.segments.len:
      let seg = addr s.segments[i]
      if seg.key != s.hoveredKey: continue
      let titleBr  = segBrush(s, seg[], cutoff)
      let prefixBr = segAccentBrush(s, seg[], cutoff)
      for copy in 0..1:
        let baseXf = REAL(HorizPadPx) + REAL(s.scrollXf) + REAL(copy * s.totalWidth)
        if seg.prefixText.len > 0:
          discard GdipFillRectangle(g, prefixBr, baseXf + REAL(seg.startX), H-2,
                                    REAL(seg.prefixWidth), 1)
        discard GdipFillRectangle(g, titleBr, baseXf + REAL(seg.prefixEndX), H-2,
                                  REAL(seg.titleWidth), 1)
    discard GdipResetClip(g)

  dragBorder()

  if s.hovering:
    discard GdipFillRectangle(g, s.brHamBg, 0, 0, H, H)
    let lw  = H * 0.5
    let gap = H * 0.22
    let cx  = H / 2
    let cy  = H / 2
    for off in [REAL(-gap), REAL(0), REAL(gap)]:
      discard GdipFillRectangle(g, s.brHamIcon, cx - lw/2, cy + off - 1, lw, 2)

proc renderFrame(hwnd: HWND, advanceSecs: float) =
  acquire(gSegLock)
  # Scroll advances under the lock so setHeadlines' reset to 0 can't be lost.
  if advanceSecs > 0 and gState.totalWidth > 0:
    gState.scrollXf -= gState.pxPerSec * advanceSecs
    if gState.scrollXf <= -gState.totalWidth.float:
      gState.scrollXf += gState.totalWidth.float
  ensureDib(gState)
  drawTicker(gState.dibG, gState)
  # Per-pixel alpha for AC_SRC_ALPHA below: only the plain background (never
  # touched by GDI+ drawing) fades with opacity; text and overlays stay opaque.
  applyBackgroundOpacity(cast[ptr UncheckedArray[uint32]](gState.dibBits),
                         gState.dibW.int * gState.dibH.int,
                         BgColor and 0x00FFFFFF'u32, gState.opacity)
  var sz = SIZE(cx: gState.dibW, cy: gState.dibH)
  release(gSegLock)
  let screenDC = GetDC(HWND(0))
  var ptSrc = POINT(x: 0, y: 0)
  var bf    = BLENDFUNCTION(BlendOp: 0, BlendFlags: 0,
                             SourceConstantAlpha: 255'u8, AlphaFormat: AC_SRC_ALPHA)
  if not gPosEstablished:
    # First call must supply pptDst so the layered surface has an initial
    # position; subsequent calls leave it nil so the render thread never
    # fights with the OS over where the window is (which breaks hover tracking).
    var rc: RECT
    discard GetWindowRect(hwnd, addr rc)
    var ptDst = POINT(x: rc.left, y: rc.top)
    discard UpdateLayeredWindow(hwnd, screenDC, addr ptDst, addr sz,
                                 gState.dibDC, addr ptSrc, COLORREF(0), addr bf, ULW_ALPHA)
    gPosEstablished = true
  else:
    discard UpdateLayeredWindow(hwnd, screenDC, nil, addr sz,
                                 gState.dibDC, addr ptSrc, COLORREF(0), addr bf, ULW_ALPHA)
  discard ReleaseDC(HWND(0), screenDC)

# Dedicated render thread — advances scroll position and presents via
# UpdateLayeredWindow, then blocks on DwmFlush() until the next monitor
# vblank. This decouples rendering from the message pump entirely so no
# WM_MOUSEMOVE or WM_TIMER latency can cause jitter.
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
    var lastTick = getMonoTime()
    while gRenderRunning:
      let animating = not gState.dragging and not gState.hoverPaused and
                      gState.totalWidth > 0
      let now     = getMonoTime()
      let elapsed = (now - lastTick).inNanoseconds.float / 1_000_000_000.0
      lastTick = now
      renderFrame(hwnd, if animating: elapsed else: 0.0)
      if animating:
        # DwmFlush fails instantly when composition is unavailable (display
        # off, some RDP sessions); sleep instead of spinning a core.
        if DwmFlush() < 0: sleep(16)
      else:
        # Nothing moves: idle until requestRender() or a 1 s tick (age dimming).
        healStuckInput(hwnd)
        discard WaitForSingleObject(gRenderEvent, 1000)
        lastTick = getMonoTime()
