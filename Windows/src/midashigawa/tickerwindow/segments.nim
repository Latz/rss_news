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

proc measureW(state: TickerState, bold: bool, text: string, utf16Text: seq[uint16]): float32 =
  ## Advance width of `text`, trailing whitespace included (the bold feed-name
  ## prefix ends in "name: " and the title is drawn right after it).
  let format = if bold: state.dwFmtBold else: state.dwFmt
  if utf16Text.len <= 1 or format == nil: return 0
  let key = $state.fontGen & (if bold: "b" else: "r") & text
  if key in gWidths: result = gWidths[key]
  else:
    var layout = createLayout(format, utf16Text, 100000, 10000)
    if layout == nil: return 0
    result = metrics(layout).widthIncludingTrailingWhitespace
    release(layout)
  gWidthsNext[key] = result

proc buildSegments*(s: TickerState): tuple[segs: seq[Segment], width: int] =
  ## Lays out and measures every headline with DirectWrite. Only
  ## reads UI-thread-owned state, so it runs outside gSegLock; the caller
  ## swaps the result in.
  if s.dwFmt == nil: return
  var xPos = 0
  var prevFeedTitle = ""
  var first = true
  for headline in s.headlines:
    let showPfx = headline.feedTitle.len > 0 and (first or headline.feedTitle != prevFeedTitle)
    let pfxText = if showPfx: headline.feedTitle & ": " else: ""
    prevFeedTitle = headline.feedTitle
    first = false
    # a feed without a parseable publish date falls back to when it was first seen
    let shownTime = if s.showPublishedTime and headline.publishedTime != fromUnix(0): headline.publishedTime
                    else: headline.firstSeenTime
    let dispTitle = if s.showAddedTime: headline.title & " (" & formatAddedTime(shownTime) & ")"
                    else: headline.title
    let pfx16 = toUtf16Z(pfxText)
    let tit16 = toUtf16Z(dispTitle)
    let pfxWf = measureW(s, true, pfxText, pfx16)
    let titWf = measureW(s, false, dispTitle, tit16)
    let pfxW  = pfxWf.int
    let titW  = titWf.int
    result.segs.add(Segment(headline:     headline,
                            key:          headlineKey(headline),
                            prefixText:   pfxText,
                            displayTitle: dispTitle,
                            prefixW:      pfx16,
                            titleW:       tit16,
                            startX:       xPos,
                            prefixEndX:   xPos + pfxW,
                            endX:         xPos + pfxW + titW,
                            prefixWidth:  pfxWf,
                            titleWidth:   titWf))
    xPos += pfxW + titW + s.separatorW
  result.width = xPos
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
