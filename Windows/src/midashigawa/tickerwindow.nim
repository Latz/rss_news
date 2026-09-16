## Win32 + GDI+ ticker window. Frameless, layered, always-on-top.
## Segments are rasterized once into a pixel strip; each frame resamples that
## strip at the fractional scroll offset (tickerlayout.resampleRow), so the
## text moves sub-pixel smoothly without being re-rendered every frame.

import std/[monotimes, times, tables, locks, os, math]
import winim/lean
import winim/inc/gdiplus
import winim/shell
import ./model
import ./tickerlayout

proc diagLog*(msg: string) =
  ## TEMPORARY diagnostic: appends a timestamped line to %APPDATA%/midashigawa/diag.log.
  ## Used to catch what triggers an unexplained shutdown -- remove once root-caused.
  try:
    let path = getConfigDir() / "midashigawa" / "diag.log"
    createDir(path.parentDir)
    let f = open(path, fmAppend)
    f.writeLine($now() & "  " & msg)
    f.close()
  except CatchableError:
    discard

proc DwmFlush(): HRESULT {.stdcall, dynlib: "dwmapi.dll", importc.}

const
  TICKER_CLASS    = "MidashigawaWnd"
  TOOLTIP_CLASS   = "MidashigawaTip"
  DragThresholdPx = 4
  ResizeBorderPx  = 6
  HorizPadPx      = 12
  VertPadPx       = 10
  BorderWidthPx   = 2
  TooltipW        = 400
  TooltipH        = 225
  TooltipMinH     = 50
  TooltipOffsetX  = 16
  TooltipOffsetY  = 20
  WND_ALPHA_DEFAULT = 190'u8
  TIMER_SCROLL    = 1
  TIMER_REFRESH   = 3
  WM_FETCHDONE*   = WM_APP + 1  # posted by fetcher.nim once a refresh cycle's results are ready
  WM_STRIPSTALE   = WM_APP + 2  # posted by the render thread: the strip no longer matches

template GET_X(lp: LPARAM): int32 = int32(int16(lp and 0xFFFF))
template GET_Y(lp: LPARAM): int32 = int32(int16((lp shr 16) and 0xFFFF))

proc argb(r, g, b: int): ARGB =
  cast[ARGB](0xFF000000'u32 or (r.uint32 shl 16) or (g.uint32 shl 8) or b.uint32)

type SuppressedHeadline* = object
  ## A headline that was fetched but excluded from the ticker because it's
  ## older than the "remove old items" cutoff (see setHeadlines) -- kept
  ## around only so the debug window can explain why it's missing.
  feedUrl*: string
  title*:   string
  ageSecs*: int64

type TickerState* = object
  hwnd*:           HWND
  tipHwnd*:        HWND
  tipH*:           int32          # last computed tooltip height, reused by moveTooltip
  hFont*:          HFONT          # GDI font – tooltip only
  gpFont*:         ptr GpFont
  gpBoldFont*:     ptr GpFont
  gpFontFamily*:   ptr GpFontFamily
  gpFmt*:          ptr GpStringFormat  # NoWrap, left, vcenter
  gpFmtCenter*:    ptr GpStringFormat  # NoWrap, centered -- "Loading" placeholder
  dibDC*:          HDC            # persistent memory DC for UpdateLayeredWindow
  dibBmp*:         HBITMAP
  dibOld*:         HGDIOBJ
  dibG*:           ptr GpGraphics # persistent GDI+ graphics over dibDC
  dibW*:           int32
  dibH*:           int32
  dibBits*:        pointer        # dibBmp's pixels, top-down BGRX
  brNew*:          ptr GpBrush    # pre-allocated brushes — avoids per-frame alloc churn
  brOld*:          ptr GpBrush
  brNormal*:       ptr GpBrush
  brBg*:           ptr GpBrush
  brAccent*:       ptr GpBrush
  brHamBg*:        ptr GpBrush
  brHamIcon*:      ptr GpBrush
  brLoad*:         ptr GpBrush
  opacity*:        uint8          # 0-255 window alpha (maps from cfg.windowOpacity)
  wndX*:           int32          # cached screen position (updated on WM_MOVE)
  wndY*:           int32
  headlines*:      seq[Headline]
  segments*:       seq[Segment]
  totalWidth*:     int
  scrollXf*:       float
  pxPerSec*:       float
  dragging*:       bool
  dragStartX*:     int32
  dragStartY*:     int32
  hovering*:       bool
  hoverPaused*:    bool
  hoveredKey*:     string
  seenTimes*:      OrderedTable[string, Time]
  suppressed*:     seq[SuppressedHeadline]
  hasLoadedOnce*:  bool
  oldAfterSeconds*:int
  removeAfterSecs*:int
  useAddedDate*:   bool
  showAddedTime*:  bool
  alwaysOnTop*:    bool
  winW*:           int32
  winH*:           int32
  separatorW*:     int            # gap reserved between headlines for the separator dot
  dotRadius*:      int
  fontFamily*:     string
  fontPointSize*:  int
  onHamburger*:    proc(x, y: int32) {.closure.}
  onGeomChanged*:  proc() {.closure.}
  onFetchDone*:    proc() {.closure.}
  onRefreshTimer*: proc() {.closure.}
  onRefresh*:      proc() {.closure.}
  onQuit*:         proc() {.closure.}
  onSavePos*:      proc() {.closure.}
  onSettings*:     proc() {.closure.}
  onToggleTop*:    proc() {.closure.}

var gState*        {.global.}: TickerState
var gdipToken      {.global.}: ULONG_PTR
var gSegLock       {.global.}: Lock       # guards gState.segments / totalWidth swap
var gRenderThread  {.global.}: Thread[HWND]
var gRenderRunning {.global.}: bool
var gPosEstablished{.global.}: bool       # first UpdateLayeredWindow has set position
var gRenderEvent   {.global.}: HANDLE     # auto-reset; wakes an idle render thread

const
  StripTileW = 4096          # GDI surface width used while rasterizing the strip
  BgColor    = 0xFF141414'u32 # argb(20, 20, 20), shared by brBg and the direct pixel fill

# The strip is rasterized on the UI thread and swapped in under gSegLock
# together with the segments it shows; the render thread only reads it.
var gStrip            {.global.}: seq[uint32] # gStripW x gStripH top-down BGRX pixels
var gStripW           {.global.}: int
var gStripH           {.global.}: int
var gStripOldCount    {.global.}: int        # dimmed segments baked into the strip
var gStripStalePosted {.global.}: bool       # WM_STRIPSTALE sent, rebuild not swapped in yet
var gStripChecked     {.global.}: MonoTime   # render thread: last dimmed-count check

proc requestRender() =
  ## Wakes the render thread while it idles (nothing scrolling) so a state
  ## change is presented immediately instead of on its next 1 s tick.
  if gRenderEvent != 0: discard SetEvent(gRenderEvent)

# ── GDI+ helpers ──────────────────────────────────────────────────────────────

proc freeGpFonts(s: var TickerState) =
  if s.gpFont     != nil: discard GdipDeleteFont(s.gpFont);           s.gpFont = nil
  if s.gpBoldFont != nil: discard GdipDeleteFont(s.gpBoldFont);       s.gpBoldFont = nil
  if s.gpFontFamily != nil: discard GdipDeleteFontFamily(s.gpFontFamily); s.gpFontFamily = nil

proc gpMeasureW(g: ptr GpGraphics, fmt: ptr GpStringFormat, font: ptr GpFont,
                text: seq[uint16]): float32 =
  ## Measures `text`'s rendered advance width. `fmt` is GenericTypographic
  ## (see applyFont), which silently excludes a string's *trailing*
  ## whitespace from GdipMeasureString's result while still advancing past
  ## it when actually drawn -- appending a sentinel character before
  ## measuring, then subtracting its own width, neutralizes that for any
  ## text ending in whitespace (e.g. the bold feed-name prefix's "name: ").
  if text.len <= 1: return 0   # just the NUL terminator
  const Sentinel = 'x'.uint16
  var withSentinel = text[0 ..< text.len - 1]
  withSentinel.add(Sentinel)
  withSentinel.add(0'u16)
  var sentinelOnly = @[Sentinel, 0'u16]
  var lay = GpRectF(X: 0, Y: 0, Width: 100000, Height: 10000)
  var box, sentinelBox: GpRectF
  discard GdipMeasureString(g, cast[LPWSTR](addr withSentinel[0]), -1, font,
                             addr lay, fmt, addr box, nil, nil)
  discard GdipMeasureString(g, cast[LPWSTR](addr sentinelOnly[0]), -1, font,
                             addr lay, fmt, addr sentinelBox, nil, nil)
  box.Width - sentinelBox.Width

# ── GDI font for tooltip ──────────────────────────────────────────────────────

proc buildGdiFont(family: string, pointSize: int): HFONT =
  let hdc = GetDC(HWND(0))
  let dpi = GetDeviceCaps(hdc, LOGPIXELSY)
  discard ReleaseDC(HWND(0), hdc)
  let h    = -MulDiv(pointSize.int32, dpi, 72)
  let wfam = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(h, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, wfam)

const TooltipFontPx = 12  # fixed tooltip text size, independent of the ticker font size

proc buildGdiFontPx(family: string, pixelHeight: int): HFONT =
  let wfam = newWideCString(if family.len > 0: family else: "Segoe UI")
  CreateFontW(-pixelHeight.int32, 0, 0, 0, FW_NORMAL, 0, 0, 0,
    DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
    CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, wfam)

# ── segment rebuild ───────────────────────────────────────────────────────────

proc buildSegments(s: TickerState): tuple[segs: seq[Segment], width: int] =
  ## Lays out and measures every headline with one shared GpGraphics. Only
  ## reads UI-thread-owned state, so it runs outside gSegLock; the caller
  ## swaps the result in.
  if s.gpFont == nil: return
  # GDI+ objects must not be used by two threads at once and the render
  # thread draws with the originals, so measure with private clones.
  var font, boldFont: ptr GpFont
  var fmt: ptr GpStringFormat
  acquire(gSegLock)
  discard GdipCloneFont(s.gpFont, addr font)
  discard GdipCloneFont(s.gpBoldFont, addr boldFont)
  discard GdipCloneStringFormat(s.gpFmt, addr fmt)
  release(gSegLock)
  let hdc = GetDC(HWND(0))
  var g: ptr GpGraphics
  discard GdipCreateFromHDC(hdc, addr g)
  # Must match buildStrip's draw-time hint (AntiAliasGridFit): that mode
  # snaps each glyph to the pixel grid, so a width measured under any other
  # hint drifts from what actually gets drawn -- more per character, so
  # longer headlines drift further -- throwing off endX and, with it, the
  # separator gap positioned from it.
  discard GdipSetTextRenderingHint(g, textRenderingHintAntiAliasGridFit)
  var x    = 0
  var prev = ""
  var first = true
  for h in s.headlines:
    let showPfx = h.feedTitle.len > 0 and (first or h.feedTitle != prev)
    let pfxText = if showPfx: h.feedTitle & ": " else: ""
    prev  = h.feedTitle
    first = false
    let dispTitle = if s.showAddedTime: h.title & " (" & formatAddedTime(h.firstSeenTime) & ")"
                    else: h.title
    let pfx16 = toUtf16Z(pfxText)
    let tit16 = toUtf16Z(dispTitle)
    let pfxWf = gpMeasureW(g, fmt, boldFont, pfx16)
    let titWf = gpMeasureW(g, fmt, font, tit16)
    let pfxW  = pfxWf.int
    let titW  = titWf.int
    result.segs.add(Segment(headline:     h,
                            key:          headlineKey(h),
                            prefixText:   pfxText,
                            displayTitle: dispTitle,
                            prefixW:      pfx16,
                            titleW:       tit16,
                            startX:       x,
                            prefixEndX:   x + pfxW,
                            endX:         x + pfxW + titW,
                            prefixWidth:  pfxWf,
                            titleWidth:   titWf))
    x += pfxW + titW + s.separatorW
  result.width = x
  discard GdipDeleteGraphics(g)
  discard ReleaseDC(HWND(0), hdc)
  discard GdipDeleteFont(font)
  discard GdipDeleteFont(boldFont)
  discard GdipDeleteStringFormat(fmt)

proc rebuildSegments(s: var TickerState, forceStrip: bool)

# ── font / layout application ─────────────────────────────────────────────────

proc applyFont*(s: var TickerState) =
  ## Creates the new fonts/formats first, swaps them in under gSegLock, and
  ## only then frees the old ones -- the render thread may be mid-draw with them.
  let famName = if s.fontFamily.len > 0: s.fontFamily else: "Segoe UI"
  let wsFam = +$famName; let wfp: LPWSTR = wsFam
  var family: ptr GpFontFamily
  var font, boldFont: ptr GpFont
  discard GdipCreateFontFamilyFromName(wfp, nil, addr family)
  discard GdipCreateFont(family, REAL(s.fontPointSize),
                          fontStyleRegular, unitPoint, addr font)
  discard GdipCreateFont(family, REAL(s.fontPointSize),
                          fontStyleBold,    unitPoint, addr boldFont)

  # GenericTypographic (cloned, since the shared instance GDI+ returns must
  # not be mutated) measures tight to the glyphs' actual ink, unlike
  # GdipCreateStringFormat's GenericDefault, which pads every string with
  # extra space reserved for compatibility with old GDI line metrics --
  # confirmed to throw segment boundaries (endX) well past a title's visible
  # end, independent of anything to do with the separator drawn there.
  var genericTypo: ptr GpStringFormat
  discard GdipStringFormatGetGenericTypographic(addr genericTypo)
  var fmt: ptr GpStringFormat
  discard GdipCloneStringFormat(genericTypo, addr fmt)
  discard GdipSetStringFormatFlags(fmt,
    INT(stringFormatFlagsNoWrap or stringFormatFlagsNoClip))
  discard GdipSetStringFormatLineAlign(fmt, stringAlignmentCenter)
  discard GdipSetStringFormatAlign(fmt, stringAlignmentNear)

  var fmtCenter: ptr GpStringFormat
  discard GdipCreateStringFormat(0, 0, addr fmtCenter)
  discard GdipSetStringFormatFlags(fmtCenter, INT(stringFormatFlagsNoWrap))
  discard GdipSetStringFormatLineAlign(fmtCenter, stringAlignmentCenter)
  discard GdipSetStringFormatAlign(fmtCenter, stringAlignmentCenter)

  let hFont = buildGdiFontPx(famName, TooltipFontPx)

  # Line height → window height
  let hdc2 = GetDC(HWND(0))
  var g2: ptr GpGraphics
  discard GdipCreateFromHDC(hdc2, addr g2)
  var lineH: REAL
  discard GdipGetFontHeight(font, g2, addr lineH)
  discard GdipDeleteGraphics(g2)
  discard ReleaseDC(HWND(0), hdc2)

  # Scales with font size so the separator stays visible at any text size;
  # drawn as a plain filled circle (see buildStrip) rather than a font
  # glyph, so its position is exact pixel math instead of font metrics.
  let dotRadius = max(2, s.fontPointSize div 4)

  let oldFamily    = s.gpFontFamily
  let oldFont      = s.gpFont
  let oldBoldFont  = s.gpBoldFont
  let oldFmt       = s.gpFmt
  let oldFmtCenter = s.gpFmtCenter
  let oldHFont     = s.hFont

  acquire(gSegLock)
  s.gpFontFamily = family
  s.gpFont       = font
  s.gpBoldFont   = boldFont
  s.gpFmt        = fmt
  s.gpFmtCenter  = fmtCenter
  s.hFont        = hFont
  s.winH         = int32(lineH) + VertPadPx
  s.dotRadius    = dotRadius
  s.separatorW   = dotRadius * 2 + 20
  release(gSegLock)

  if oldFont      != nil: discard GdipDeleteFont(oldFont)
  if oldBoldFont  != nil: discard GdipDeleteFont(oldBoldFont)
  if oldFamily    != nil: discard GdipDeleteFontFamily(oldFamily)
  if oldFmt       != nil: discard GdipDeleteStringFormat(oldFmt)
  if oldFmtCenter != nil: discard GdipDeleteStringFormat(oldFmtCenter)
  if oldHFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](oldHFont))

  if s.hwnd != HWND(0):
    discard SetWindowPos(s.hwnd, HWND(0), 0, 0, s.winW, s.winH,
                          SWP_NOMOVE or SWP_NOZORDER or SWP_NOACTIVATE)
    rebuildSegments(s, forceStrip = true)

# ── GDI+ drawing ──────────────────────────────────────────────────────────────

proc solidBrush(color: ARGB): ptr GpBrush =
  var b: ptr GpSolidFill
  discard GdipCreateSolidFill(color, addr b)
  cast[ptr GpBrush](b)

proc freeBrushes(s: var TickerState) =
  template del(b: untyped) =
    if b != nil: discard GdipDeleteBrush(b); b = nil
  del s.brNew; del s.brOld; del s.brNormal; del s.brBg
  del s.brAccent; del s.brHamBg; del s.brHamIcon; del s.brLoad

proc buildBrushes(s: var TickerState) =
  freeBrushes(s)
  s.brNew     = solidBrush(argb(255, 100, 100))
  s.brOld     = solidBrush(argb(130, 130, 130))
  s.brNormal  = solidBrush(argb(240, 240, 240))
  s.brBg      = solidBrush(cast[ARGB](BgColor))
  s.brAccent  = solidBrush(argb(64,  156, 255))
  s.brHamBg   = solidBrush(argb(30,  30,  30))
  s.brHamIcon = solidBrush(argb(220, 220, 220))
  s.brLoad    = solidBrush(argb(200, 200, 200))

proc freeDib(s: var TickerState) =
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

proc buildStrip(s: TickerState, segs: seq[Segment], total, H: int):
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
  discard GdipSetTextRenderingHint(g, textRenderingHintAntiAliasGridFit)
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

proc installLayout(s: var TickerState, segs: sink seq[Segment], width: int) =
  ## UI thread: swaps in a new segment list. The strip is re-rasterized (here,
  ## never on the render thread) only when the layout really changed, and the
  ## headline at the left edge stays where it is.
  let H = s.winH.int
  if sameLayout(s.segments, segs) and gStripW == width and gStripH == H:
    acquire(gSegLock)
    s.segments = segs   # same pixels, but fresh headline data for tooltips/links
    release(gSegLock)
    return
  var strip: tuple[pixels: seq[uint32], oldCount: int]
  if width > 0 and H > 0:
    strip = buildStrip(s, segs, width, H)
  acquire(gSegLock)
  s.scrollXf        = anchoredScrollX(s.segments, s.totalWidth, s.scrollXf, segs, width)
  s.segments        = segs
  s.totalWidth      = width
  gStrip            = move strip.pixels
  gStripW           = width
  gStripH           = H
  gStripOldCount    = strip.oldCount
  gStripStalePosted = false
  release(gSegLock)
  requestRender()

proc refreshStrip(s: var TickerState) =
  ## UI thread: re-rasterizes the strip for the current segments (glyphs,
  ## height or dimming changed without the layout changing) and swaps it in.
  let H = s.winH.int
  var strip: tuple[pixels: seq[uint32], oldCount: int]
  if s.totalWidth > 0 and H > 0:
    strip = buildStrip(s, s.segments, s.totalWidth, H)
  acquire(gSegLock)
  gStrip            = move strip.pixels
  gStripW           = s.totalWidth
  gStripH           = H
  gStripOldCount    = strip.oldCount
  gStripStalePosted = false
  release(gSegLock)
  requestRender()

proc rebuildSegments(s: var TickerState, forceStrip: bool) =
  if s.gpFont == nil: return
  let (segs, width) = buildSegments(s)
  if forceStrip and sameLayout(s.segments, segs):
    refreshStrip(s)   # same positions but new glyphs, e.g. a font with identical metrics
  else:
    installLayout(s, segs, width)

proc checkStrip(s: var TickerState) =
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
proc renderLoop(hwnd: HWND) {.thread.} =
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
        discard WaitForSingleObject(gRenderEvent, 1000)
        lastTick = getMonoTime()

# ── tooltip window ────────────────────────────────────────────────────────────

var tipSummary {.global.}: string

proc tipWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM,
                lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    GetClientRect(hwnd, addr rc)
    let bgBr = CreateSolidBrush(RGB(20, 20, 30))
    FillRect(hdc, addr rc, bgBr)
    discard DeleteObject(cast[HGDIOBJ](bgBr))
    let bdBr = CreateSolidBrush(RGB(64, 156, 255))
    var top = RECT(left:0, top:0, right:rc.right, bottom:1)
    var bot = RECT(left:0, top:rc.bottom-1, right:rc.right, bottom:rc.bottom)
    var lft = RECT(left:0, top:0, right:1, bottom:rc.bottom)
    var rgt = RECT(left:rc.right-1, top:0, right:rc.right, bottom:rc.bottom)
    FillRect(hdc, addr top, bdBr); FillRect(hdc, addr bot, bdBr)
    FillRect(hdc, addr lft, bdBr); FillRect(hdc, addr rgt, bdBr)
    discard DeleteObject(cast[HGDIOBJ](bdBr))
    discard SetBkMode(hdc, TRANSPARENT)
    discard SetTextColor(hdc, RGB(240, 240, 240))
    discard SelectObject(hdc, cast[HGDIOBJ](gState.hFont))
    var txtRc = RECT(left:6, top:6, right:rc.right-6, bottom:rc.bottom-6)
    if tipSummary.len > 0:
      discard DrawTextW(hdc, newWideCString(tipSummary), -1, addr txtRc,
                         DT_LEFT or DT_TOP or DT_WORDBREAK)
    EndPaint(hwnd, addr ps)
    result = 0
  of WM_NCHITTEST:
    result = HTTRANSPARENT
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc tooltipPos(s: TickerState, x, h: int32): tuple[x, y: int32] =
  ## Keeps the tooltip inside the ticker's monitor work area: flips
  ## above/below the ticker if the default side would run off-screen.
  var mi: MONITORINFO
  mi.cbSize = sizeof(MONITORINFO).DWORD
  discard GetMonitorInfoW(MonitorFromWindow(s.hwnd, MONITOR_DEFAULTTONEAREST), addr mi)
  let wa = mi.rcWork
  let yBelow = s.wndY + s.winH + TooltipOffsetY
  let yAbove = s.wndY - TooltipOffsetY - h
  result.y =
    if yBelow + h <= wa.bottom: yBelow
    elif yAbove >= wa.top: yAbove
    else: clamp(yBelow, wa.top, wa.bottom - h)  # ponytail: screen too short for either side, clamp as last resort
  result.x = clamp(x + TooltipOffsetX, wa.left, wa.right - TooltipW)

proc showTooltip*(s: var TickerState, summary: string, x, y: int32) =
  if s.tipHwnd == HWND(0): return
  tipSummary = summary
  let hdc = GetDC(s.tipHwnd)
  let old = SelectObject(hdc, cast[HGDIOBJ](s.hFont))
  var mr = RECT(left:0, top:0, right: TooltipW - 12, bottom: 10000)
  let ws = newWideCString(summary)
  discard DrawTextW(hdc, ws, -1, addr mr,
                    DT_LEFT or DT_TOP or DT_WORDBREAK or DT_CALCRECT)
  discard SelectObject(hdc, old)
  discard ReleaseDC(s.tipHwnd, hdc)
  let h = clamp(mr.bottom + 12, TooltipMinH, TooltipH)
  s.tipH = h.int32
  let (tx, ty) = tooltipPos(s, x, s.tipH)
  discard SetWindowPos(s.tipHwnd, HWND_TOPMOST, tx, ty,
                        TooltipW.int32, h.int32, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(s.tipHwnd, nil, TRUE)

proc hideTooltip*(s: var TickerState) =
  if s.tipHwnd != HWND(0):
    discard ShowWindow(s.tipHwnd, SW_HIDE)

proc moveTooltip(s: TickerState, x, y: int32) =
  ## Follows the cursor over the same headline without re-measuring/repainting.
  if s.tipHwnd != HWND(0):
    let (tx, ty) = tooltipPos(s, x, s.tipH)
    discard SetWindowPos(s.tipHwnd, HWND(0), tx, ty,
                          0, 0, SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE)

proc setHover(s: var TickerState, key: string) =
  ## The render thread reads hoveredKey while drawing -- swap it under
  ## gSegLock so the old string buffer is never freed mid-read.
  if key == s.hoveredKey and s.hoverPaused == (key.len > 0): return
  acquire(gSegLock)
  s.hoveredKey  = key
  s.hoverPaused = key.len > 0
  release(gSegLock)
  requestRender()

# ── main window procedure ─────────────────────────────────────────────────────

proc tickerWndProc*(hwnd: HWND, msg: UINT, wParam: WPARAM,
                    lParam: LPARAM): LRESULT {.stdcall.} =
  case msg

  of WM_CREATE:
    gState.hwnd = hwnd
    var rc: RECT; discard GetWindowRect(hwnd, addr rc)
    gState.wndX = rc.left; gState.wndY = rc.top
    result = 0

  of WM_MOVE:
    gState.wndX = GET_X(lParam)
    gState.wndY = GET_Y(lParam)
    result = 0

  of WM_TIMER:
    case wParam.int
    of TIMER_REFRESH:
      if not gState.onRefreshTimer.isNil: gState.onRefreshTimer()
    else: discard
    result = 0

  of WM_FETCHDONE:
    if not gState.onFetchDone.isNil: gState.onFetchDone()
    result = 0

  of WM_STRIPSTALE:
    refreshStrip(gState)
    result = 0

  of WM_PAINT:
    discard ValidateRect(hwnd, nil)  # render thread owns all drawing
    result = 0

  of WM_LBUTTONDOWN:
    let x = GET_X(lParam)
    let y = GET_Y(lParam)
    gState.dragStartX = x
    gState.dragStartY = y
    gState.dragging   = false
    if x < ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTLEFT), 0)
    elif x >= gState.winW - ResizeBorderPx:
      ReleaseCapture()
      discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTRIGHT), 0)
    result = 0

  of WM_MOUSEMOVE:
    let x = GET_X(lParam)
    let y = GET_Y(lParam)
    if (wParam.int and MK_LBUTTON.int) != 0:
      if not gState.dragging:
        let dx = x - gState.dragStartX
        let dy = y - gState.dragStartY
        if abs(dx) > DragThresholdPx or abs(dy) > DragThresholdPx:
          gState.dragging = true
          ReleaseCapture()
          discard SendMessageW(hwnd, WM_NCLBUTTONDOWN, WPARAM(HTCAPTION), 0)
          gState.dragging    = false
          setHover(gState, "")
          gState.dragStartX  = x
          gState.dragStartY  = y
          hideTooltip(gState)
    else:
      var tme: TTRACKMOUSEEVENT
      tme.cbSize    = DWORD(sizeof(TTRACKMOUSEEVENT))
      tme.dwFlags   = TME_LEAVE
      tme.hwndTrack = hwnd
      discard TrackMouseEvent(addr tme)

      var newKey = ""
      if x >= gState.winH and x < gState.winW - HorizPadPx:
        let idx = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, x.int - HorizPadPx)
        if idx >= 0 and gState.segments[idx].headline.title.len > 0:
          newKey = gState.segments[idx].key
          var pt = POINT(x: x, y: y)
          ClientToScreen(hwnd, addr pt)
          if newKey != gState.hoveredKey:
            showTooltip(gState, gState.segments[idx].headline.summary, pt.x, pt.y)
          else:
            moveTooltip(gState, pt.x, pt.y)
        else:
          hideTooltip(gState)
      else:
        hideTooltip(gState)

      setHover(gState, newKey)

      if x < ResizeBorderPx or x >= gState.winW - ResizeBorderPx:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_SIZEWE))
      elif newKey.len > 0:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_HAND))
      else:
        discard SetCursor(LoadCursorW(HINSTANCE(0), IDC_ARROW))

    if not gState.hovering:
      gState.hovering = true
      requestRender()
    result = 0

  of WM_MOUSELEAVE:
    gState.hovering = false
    setHover(gState, "")
    hideTooltip(gState)
    requestRender()
    result = 0

  of WM_LBUTTONUP:
    if not gState.dragging:
      let x   = GET_X(lParam)
      let hbW = gState.winH
      if gState.hovering and x < hbW:
        if not gState.onHamburger.isNil:
          var pt = POINT(x: x, y: GET_Y(lParam))
          ClientToScreen(hwnd, addr pt)
          gState.onHamburger(pt.x, pt.y)
      elif x >= HorizPadPx and x < gState.winW - HorizPadPx:
        let idx = segmentIndexAt(gState.segments, gState.totalWidth,
                                 gState.scrollXf.int, x.int - HorizPadPx)
        if idx >= 0 and gState.segments[idx].headline.link.len > 0:
          discard ShellExecuteW(HWND(0), newWideCString("open"),
                                 newWideCString(gState.segments[idx].headline.link),
                                 nil, nil, SW_SHOWNORMAL)
    else:
      if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    gState.dragging = false
    result = 0

  of WM_SETCURSOR:
    result = 1

  of WM_THEMECHANGED:
    gPosEstablished = false
    requestRender()
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_EXITSIZEMOVE:
    gState.dragging = false
    setHover(gState, "")
    hideTooltip(gState)
    requestRender()
    if not gState.onGeomChanged.isNil: gState.onGeomChanged()
    result = 0

  of WM_SIZE:
    acquire(gSegLock)   # the render thread sizes its DIB from these
    gState.winW = LOWORD(lParam).int32
    gState.winH = HIWORD(lParam).int32
    release(gSegLock)
    requestRender()
    result = 0

  of WM_COMMAND:
    let id = LOWORD(wParam).int
    case id
    of 1001:
      if not gState.onRefresh.isNil:   gState.onRefresh()
    of 1002:
      if not gState.onToggleTop.isNil: gState.onToggleTop()
    of 1003:
      if not gState.onSavePos.isNil:   gState.onSavePos()
    of 1004:
      if not gState.onSettings.isNil:  gState.onSettings()
    of 1005:
      if not gState.onQuit.isNil:      gState.onQuit()
    else:
      discard
    result = 0

  of WM_CLOSE:
    diagLog("WM_CLOSE received (wParam=" & $wParam & " lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_QUERYENDSESSION:
    diagLog("WM_QUERYENDSESSION received (lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_ENDSESSION:
    diagLog("WM_ENDSESSION received (wParam=" & $wParam & " lParam=" & $lParam & ")")
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

  of WM_DESTROY:
    diagLog("WM_DESTROY -- tearing down")
    gRenderRunning = false
    requestRender()   # an idle render thread is blocked in WaitForSingleObject
    joinThread(gRenderThread)
    discard CloseHandle(gRenderEvent)
    gRenderEvent = 0
    discard KillTimer(hwnd, TIMER_REFRESH)
    if gState.tipHwnd != HWND(0):
      discard DestroyWindow(gState.tipHwnd)
    freeDib(gState)
    freeBrushes(gState)
    freeGpFonts(gState)
    if gState.gpFmt != nil: discard GdipDeleteStringFormat(gState.gpFmt)
    if gState.gpFmtCenter != nil: discard GdipDeleteStringFormat(gState.gpFmtCenter)
    if gState.hFont != HFONT(0): discard DeleteObject(cast[HGDIOBJ](gState.hFont))
    GdiplusShutdown(gdipToken)
    PostQuitMessage(0)
    result = 0

  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

# ── public API ────────────────────────────────────────────────────────────────

proc setHeadlines*(feedResults: seq[FeedResult]) =
  var hs: seq[Headline] = @[]
  var suppressed: seq[SuppressedHeadline] = @[]
  let now = getTime()
  for fr in feedResults:
    if not fr.ok: continue
    for h in fr.items:
      var hh = h
      let key = headlineKey(h)
      if gState.seenTimes.hasKey(key):
        hh.isNew         = false
        hh.firstSeenTime = gState.seenTimes[key]
      else:
        hh.isNew         = gState.hasLoadedOnce
        hh.firstSeenTime = now
        gState.seenTimes[key] = now
      if gState.removeAfterSecs > 0:
        let ageTime = if gState.useAddedDate: hh.firstSeenTime else: hh.publishedTime
        let age = now - ageTime
        if age > initDuration(seconds = gState.removeAfterSecs):
          suppressed.add(SuppressedHeadline(feedUrl: fr.url, title: hh.title,
                                             ageSecs: age.inSeconds))
          continue
      hs.add(hh)
  # headlines/suppressed are UI-thread-only; installLayout does the locked swap.
  gState.headlines     = hs
  gState.suppressed    = suppressed
  gState.hasLoadedOnce = true
  let (segs, width) = buildSegments(gState)
  installLayout(gState, segs, width)

proc suppressedHeadlines*(): seq[SuppressedHeadline] = gState.suppressed

proc activeHeadlines*(): seq[Headline] = gState.headlines

proc getWindowPos*(): tuple[x, y, w: int] =
  if gState.hwnd == HWND(0): return (0, 0, 480)
  var rc: RECT
  discard GetWindowRect(gState.hwnd, addr rc)
  (rc.left.int, rc.top.int, (rc.right - rc.left).int)

proc setAlwaysOnTop*(on: bool) =
  gState.alwaysOnTop = on
  if gState.hwnd == HWND(0): return
  let z = if on: HWND_TOPMOST else: HWND_NOTOPMOST
  discard SetWindowPos(gState.hwnd, z, 0, 0, 0, 0,
                        SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

proc setOpacity*(v: float) =
  gState.opacity = uint8(clamp(int(v * 255.0 + 0.5), 0, 255))
  requestRender()

proc setScrollSpeed*(pxPerSec: int) =
  gState.pxPerSec = pxPerSec.float

proc setShowAddedTime*(on: bool) =
  if gState.showAddedTime == on: return
  gState.showAddedTime = on
  rebuildSegments(gState, forceStrip = false)

proc invalidateStrip*() =
  ## Age/dimming settings changed: re-rasterize the strip now, on the UI thread.
  refreshStrip(gState)

proc setRefreshInterval*(minutes: int) =
  if gState.hwnd != HWND(0):
    discard KillTimer(gState.hwnd, TIMER_REFRESH)
    discard SetTimer(gState.hwnd, TIMER_REFRESH, UINT(minutes * 60_000), nil)

proc registerClasses*() =
  var si: GdiplusStartupInput
  si.GdiplusVersion = 1
  discard GdiplusStartup(addr gdipToken, addr si, nil)

  var wc: WNDCLASSEXW
  wc.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wc.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wc.lpfnWndProc   = tickerWndProc
  wc.hInstance     = GetModuleHandleW(nil)
  wc.hbrBackground = 0
  let wsC1 = +$TICKER_CLASS
  wc.lpszClassName = wsC1
  wc.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wc)

  var wt: WNDCLASSEXW
  wt.cbSize        = UINT(sizeof(WNDCLASSEXW))
  wt.style         = UINT(CS_HREDRAW or CS_VREDRAW)
  wt.lpfnWndProc   = tipWndProc
  wt.hInstance     = GetModuleHandleW(nil)
  wt.hbrBackground = 0
  let wsC2 = +$TOOLTIP_CLASS
  wt.lpszClassName = wsC2
  wt.hCursor       = LoadCursorW(0, IDC_ARROW)
  discard RegisterClassExW(addr wt)

proc createTickerWindow*(x, y, w: int32; family: string; pointSize: int;
                          pxPerSec: int; alwaysOnTop: bool;
                          opacity: float = 0.9): HWND =
  initLock(gSegLock)   # applyFont and WM_SIZE (sent inside CreateWindowExW) take it
  gRenderEvent = CreateEventW(nil, FALSE, FALSE, nil)
  gState.fontFamily    = family
  gState.fontPointSize = pointSize
  gState.pxPerSec      = pxPerSec.float
  gState.alwaysOnTop   = alwaysOnTop
  gState.winW          = w
  gState.opacity       = uint8(clamp(int(opacity * 255.0 + 0.5), 0, 255))
  applyFont(gState)
  buildBrushes(gState)

  let exStyle = DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_LAYERED or WS_EX_NOACTIVATE)
  result = CreateWindowExW(
    exStyle,
    TICKER_CLASS, "Midashigawa",
    DWORD(WS_POPUP or WS_VISIBLE),
    x, y, w, gState.winH,
    0, 0, GetModuleHandleW(nil), nil)

  if not alwaysOnTop:
    discard SetWindowPos(result, HWND_NOTOPMOST, 0, 0, 0, 0,
                          SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE)

  gState.tipHwnd = CreateWindowExW(
    DWORD(WS_EX_TOPMOST or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE or WS_EX_LAYERED),
    TOOLTIP_CLASS, "",
    DWORD(WS_POPUP),
    0, 0, TooltipW.int32, TooltipH.int32,
    0, 0, GetModuleHandleW(nil), nil)
  discard SetLayeredWindowAttributes(gState.tipHwnd, COLORREF(0), 230'u8, LWA_ALPHA)

  gRenderRunning = true
  createThread(gRenderThread, renderLoop, result)
