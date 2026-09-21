## Text-segment layout: measuring headlines, rebuilding the segment list,
## and swapping the result in.

import std/[locks, times, tables]
import winim/lean
import ./state
import ./gpu
import ../tickerlayout

# UI-thread only. Widths from the previous build, keyed by font generation,
# weight and text: a refresh usually brings mostly the same headlines, so
# they are looked up instead of re-laid-out. Each build keeps only what it used.
var gWidths, gWidthsNext: Table[string, float32]

proc measureW(s: TickerState, bold: bool, text: string, w: seq[uint16]): float32 =
  ## Advance width of `text`, trailing whitespace included (the bold feed-name
  ## prefix ends in "name: " and the title is drawn right after it).
  let fmt = if bold: s.dwFmtBold else: s.dwFmt
  if w.len <= 1 or fmt == nil: return 0
  let key = $s.fontGen & (if bold: "b" else: "r") & text
  if key in gWidths: result = gWidths[key]
  else:
    var lay = createLayout(fmt, w, 100000, 10000)
    if lay == nil: return 0
    result = metrics(lay).widthIncludingTrailingWhitespace
    release(lay)
  gWidthsNext[key] = result

proc buildSegments*(s: TickerState): tuple[segs: seq[Segment], width: int] =
  ## Lays out and measures every headline with DirectWrite. Only
  ## reads UI-thread-owned state, so it runs outside gSegLock; the caller
  ## swaps the result in.
  if s.dwFmt == nil: return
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
    let pfxWf = measureW(s, true, pfxText, pfx16)
    let titWf = measureW(s, false, dispTitle, tit16)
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
  swap(gWidths, gWidthsNext)
  gWidthsNext.clear()

proc installLayout*(s: var TickerState, segs: sink seq[Segment], width: int) =
  ## UI thread: swaps in a new segment list. When the layout really changed the
  ## headline at the left edge stays where it is; otherwise only the headline
  ## data (tooltips/links) is refreshed.
  let same = sameLayout(s.segments, segs)
  acquire(gSegLock)
  if not same:
    s.scrollXf   = anchoredScrollX(s.segments, s.totalWidth, s.scrollXf, segs, width)
    s.totalWidth = width
    inc s.segGen
  s.segments = segs
  release(gSegLock)
  requestRender()

proc rebuildSegments*(s: var TickerState) =
  if s.dwFmt == nil: return
  let (segs, width) = buildSegments(s)
  installLayout(s, segs, width)
