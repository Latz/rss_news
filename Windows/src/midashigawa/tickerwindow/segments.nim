## Text-segment layout: measuring headlines, rebuilding the segment list,
## and swapping a freshly-rasterized strip in.

import std/[locks, times]
import winim/lean
import winim/inc/gdiplus
import ./state
import ./render
import ../tickerlayout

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

proc buildSegments*(s: TickerState): tuple[segs: seq[Segment], width: int] =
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
  # Must match buildStrip's draw-time hint. Plain AntiAlias, not GridFit:
  # GridFit measures each headline wider than it is drawn (13-28 px per
  # headline, growing with length), which pushed the separator dot off-center.
  discard GdipSetTextRenderingHint(g, textRenderingHintAntiAlias)
  var x    = 0
  var prev = ""
  var first = true
  for h in s.headlines:
    let showPfx = h.feedTitle.len > 0 and (first or h.feedTitle != prev)
    let pfxText = if showPfx: h.feedTitle & ": " else: ""
    prev  = h.feedTitle
    first = false
    # a feed without a parseable publish date falls back to when it was first seen
    let shownTime = if s.showPublishedTime and h.publishedTime != fromUnix(0): h.publishedTime
                    else: h.firstSeenTime
    let dispTitle = if s.showAddedTime: h.title & " (" & formatAddedTime(shownTime) & ")"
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

proc installLayout*(s: var TickerState, segs: sink seq[Segment], width: int) =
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

proc refreshStrip*(s: var TickerState) =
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

proc rebuildSegments*(s: var TickerState, forceStrip: bool) =
  if s.gpFont == nil: return
  let (segs, width) = buildSegments(s)
  if forceStrip and sameLayout(s.segments, segs):
    refreshStrip(s)   # same positions but new glyphs, e.g. a font with identical metrics
  else:
    installLayout(s, segs, width)
