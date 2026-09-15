## Pure ticker-layout logic: the headline segment shape and the wraparound
## hit-testing/dedup-key math that TickerWidget (tickerwindow.nim) uses.
## Deliberately kept Qt-free (only depends on ./model) so it's testable
## without the Qt toolchain -- see tests/test_tickerlayout.nim.

import std/[strutils, times, hashes, uri, math]
import ./model

type
  Segment* = object
    headline*:    Headline
    prefixText*:  string   # bold "<feed title>: " prefix, empty if the feed has none
    displayTitle*: string  # headline.title, or with a debug age suffix under -d:dtDebugAge
    startX*:      int
    prefixEndX*:  int      # where the bold prefix ends and the regular title begins
    endX*:        int
    prefixWidth*: float    # pixel width of prefixText (cached to avoid per-frame measurement)
    titleWidth*:  float    # pixel width of displayTitle (cached)
    key*:         string   # headlineKey(headline), cached so hover/draw never re-parse the link
    prefixW*:     seq[uint16] # NUL-terminated UTF-16 of prefixText (see toUtf16Z)
    titleW*:      seq[uint16] # NUL-terminated UTF-16 of displayTitle

proc toUtf16Z*(s: string): seq[uint16] =
  ## NUL-terminated UTF-16 copy of `s`, built once per layout so drawing
  ## doesn't convert every frame. A plain seq rather than WideCStringObj,
  ## which can't be copied and so can't live in a copyable Segment.
  let w = newWideCString(s)
  result = newSeq[uint16](w.len + 1)
  for i in 0 ..< w.len:
    result[i] = cast[uint16](w[i])

proc formatAddedTime*(t: Time): string =
  ## Renders the local clock time a headline was first seen, e.g. "16:23".
  t.local().format("HH:mm")

proc normalizeLink(link: string): string =
  ## Light, conservative URL normalization for dedup purposes: strips a
  ## #fragment and one trailing slash, lowercases scheme+host only (path and
  ## query stay case-sensitive -- some servers do treat paths that way).
  ## Deliberately does NOT strip tracking query params (utm_* etc.) -- a
  ## much larger and more failure-prone scope than this needs to cover.
  if link.len == 0:
    return link
  try:
    var u = parseUri(link)
    u.scheme = u.scheme.toLowerAscii()
    u.hostname = u.hostname.toLowerAscii()
    u.anchor = ""
    if u.path.len > 1 and u.path[^1] == '/':
      u.path = u.path[0 ..< ^1]
    $u
  except ValueError:
    link

proc headlineKey*(h: Headline): string =
  ## Identity used to detect "seen before" across refreshes, in priority
  ## order:
  ##  1. guid/id -- namespaced by feedUrl, since RSS/Atom only guarantee
  ##     guid uniqueness WITHIN a feed, not globally.
  ##  2. normalized link -- NOT namespaced by feedUrl, preserving the
  ##     existing behavior where two different feeds linking to the
  ##     identical article URL dedupe together.
  ##  3. content hash of title+summary -- namespaced by feedUrl (a hash
  ##     collision across unrelated feeds isn't inherently meaningful),
  ##     used only when neither guid nor link is available, so the item
  ##     isn't left unidentifiable (which would make it look "new" on
  ##     every refresh).
  if h.guid.len > 0:
    h.feedUrl & "#" & h.guid
  elif h.link.len > 0:
    normalizeLink(h.link)
  else:
    h.feedUrl & "#" & $hash(h.title & "\n" & h.summary)

proc firstVisibleIndex*(segments: seq[Segment], minEndX: int): int =
  ## Index of the first segment whose endX > minEndX, found by binary
  ## search over the monotonically increasing endX values built by
  ## rebuildSegments. Used to skip straight to the first on-screen segment
  ## in paintEvent's draw loop instead of scanning every segment every
  ## frame. Returns segments.len if every segment ends at or before minEndX.
  var lo = 0
  var hi = segments.len
  while lo < hi:
    let mid = (lo + hi) div 2
    if segments[mid].endX <= minEndX:
      lo = mid + 1
    else:
      hi = mid
  result = lo

proc tooltipHeight*(measuredTextHeight, chromePx, minHeight, maxHeight: int): int =
  ## Height for the hover-summary popup: the wrapped text's measured height
  ## plus chrome (padding+border) on both top and bottom, clamped so it
  ## never shrinks below a floor (a one-word summary shouldn't collapse) or
  ## grows past the 16:9 cap (see TooltipHeight in tickerwindow.nim).
  clamp(measuredTextHeight + 2 * chromePx, minHeight, maxHeight)

proc segmentIndexAt*(segments: seq[Segment], totalWidth, scrollX, x: int): int =
  ## Index of the headline segment under widget-local x, given the current
  ## scroll offset, or -1 when nothing matches (e.g. a separator gap). The
  ## ticker loops the whole segment list end to end, so x is wrapped into
  ## [0, totalWidth) with `mod` first -- this is what makes hovering/clicking
  ## work on the second, looped-back copy too. Binary search via
  ## firstVisibleIndex, since endX increases monotonically.
  if totalWidth <= 0 or segments.len == 0:
    return -1
  var contentX = (x - scrollX) mod totalWidth
  if contentX < 0:
    contentX += totalWidth
  let i = firstVisibleIndex(segments, contentX)
  if i < segments.len and contentX >= segments[i].startX: i else: -1

proc segmentAt*(segments: seq[Segment], totalWidth, scrollX, x: int): Segment =
  ## segmentIndexAt returning the segment itself, or a zero-value Segment
  ## (empty headline) when nothing matches.
  let i = segmentIndexAt(segments, totalWidth, scrollX, x)
  if i >= 0: segments[i] else: Segment()

proc lerpPixel*(a, b: uint32, weight: uint32): uint32 {.inline.} =
  ## Per-channel blend of two BGRX pixels, `weight` being b's share in 0..256.
  ## Alpha is forced opaque (the layered window uses constant alpha only).
  let iw = 256'u32 - weight
  let bl = ((a and 0xFF) * iw + (b and 0xFF) * weight) shr 8
  let gr = (((a shr 8) and 0xFF) * iw + ((b shr 8) and 0xFF) * weight) shr 8
  let rd = (((a shr 16) and 0xFF) * iw + ((b shr 16) and 0xFF) * weight) shr 8
  0xFF000000'u32 or (rd shl 16) or (gr shl 8) or bl

proc resampleRow*(src: ptr UncheckedArray[uint32], srcLen: int,
                  dst: ptr UncheckedArray[uint32], dstLen: int,
                  startCol: int, weight: uint32) =
  ## Fills `dst` with the looping strip row `src` sampled from column
  ## startCol + weight/256 onward, blending each pixel with its right
  ## neighbour and wrapping at the strip's end. This box-filters a
  ## fractional scroll offset, so the pre-rendered strip moves sub-pixel
  ## smoothly without re-rasterizing any text.
  if srcLen <= 0: return
  var ci = startCol mod srcLen
  if ci < 0: ci += srcLen
  for x in 0 ..< dstLen:
    let ni = if ci + 1 == srcLen: 0 else: ci + 1
    dst[x] = lerpPixel(src[ci], src[ni], weight)
    ci = ni

proc applyBackgroundOpacity*(pixels: ptr UncheckedArray[uint32], count: int,
                             bgRGB: uint32, opacity: uint8) =
  ## Gives the window per-pixel alpha for UpdateLayeredWindow's AC_SRC_ALPHA
  ## mode, so opacity fades only the plain background: a pixel whose RGB
  ## exactly matches `bgRGB` -- untouched by any drawing -- is faded to
  ## `opacity` (and premultiplied, as AC_SRC_ALPHA requires); every other
  ## pixel -- headline text, separator dots, hover underline, drag border,
  ## hamburger icon -- is forced fully opaque.
  let o = opacity.uint32
  for i in 0 ..< count:
    let px = pixels[i]
    let rgb = px and 0x00FFFFFF'u32
    if rgb == bgRGB:
      if o == 255'u32:
        pixels[i] = 0xFF000000'u32 or rgb
      else:
        let b = ((rgb and 0xFF) * o) div 255
        let g = (((rgb shr 8) and 0xFF) * o) div 255
        let r = (((rgb shr 16) and 0xFF) * o) div 255
        pixels[i] = (o shl 24) or (r shl 16) or (g shl 8) or b
    else:
      pixels[i] = 0xFF000000'u32 or rgb

proc sameLayout*(a, b: seq[Segment]): bool =
  ## True when both layouts rasterize to identical strip pixels, so a new
  ## segment list can be swapped in without rebuilding the strip or moving
  ## the scroll position.
  if a.len != b.len: return false
  for i in 0 ..< a.len:
    if a[i].key != b[i].key or a[i].startX != b[i].startX or
       a[i].prefixEndX != b[i].prefixEndX or a[i].endX != b[i].endX or
       a[i].prefixText != b[i].prefixText or a[i].displayTitle != b[i].displayTitle or
       a[i].headline.isNew != b[i].headline.isNew:
      return false
  true

proc anchoredScrollX*(oldSegs: seq[Segment], oldTotal: int, oldScroll: float,
                      newSegs: seq[Segment], newTotal: int): float =
  ## Scroll offset for newSegs that keeps the headline at the ticker's left
  ## edge exactly where it is (including how far into it -- or, inside a
  ## separator gap, how far before it -- the edge sits). If that headline was
  ## removed (e.g. aged out in "remove old items" mode), the next headline in
  ## the old order that still exists moves to the edge instead, so the ticker
  ## carries on rather than restarting. Returns 0 only when none survived.
  if oldTotal <= 0 or newTotal <= 0 or oldSegs.len == 0: return 0.0
  let c = floorMod(-oldScroll, oldTotal.float)   # strip x at the left edge
  var anchor = firstVisibleIndex(oldSegs, int(floor(c)))
  let offset =
    if anchor < oldSegs.len: c - oldSegs[anchor].startX.float
    else: c - float(oldTotal + oldSegs[0].startX) # gap after the last one
  if anchor >= oldSegs.len: anchor = 0
  for k in 0 ..< oldSegs.len:
    let key = oldSegs[(anchor + k) mod oldSegs.len].key
    for seg in newSegs:
      if seg.key == key:
        let off = if k == 0: offset else: 0.0   # a successor starts right at the edge
        return -floorMod(seg.startX.float + off, newTotal.float)
  0.0
