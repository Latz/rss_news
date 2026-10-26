## Text helpers of the board drawing, generic over the platform canvas: memoized measuring, ellipsis / fitting to a box,
## pills and badges. Call `clearTextCache()` whenever the fonts are rebuilt.

import std/[tables, unicode]
import ../config, ../i18n
import ./[layout, themecolors, boardtypes]

# ---------------------------------------------------------------- text measuring (memoized)

type TextKey = tuple[font: int, text: string, width: float32, height: float32]

var
  gMeasureCache: Table[TextKey, float32]   ## width / wrapped height of a text
  gFitCache: Table[TextKey, string]        ## ellipsize / fitText results
const TextCacheLimit = 4096

proc clearTextCache*() =
  ## Call whenever the fonts are rebuilt: the cached sizes belong to the old ones.
  gMeasureCache.clear(); gFitCache.clear()

proc measure*[C](canvas: var C, font: FontRole, text: string): float32 =
  ## Width of `text` on one line. Memoized: building a text layout is the costly part of a paint.
  mixin measureRaw
  let key: TextKey = (ord font, text, 0'f32, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = measureRaw(canvas, font, text)
  gMeasureCache[key] = result

proc textHeightOf*[C](canvas: var C, font: FontRole, text: string, width: float32): float32 =
  ## Height of `text` wrapped to `width` (0 if it cannot be laid out). Memoized like `measure`.
  mixin textHeightRaw
  let key: TextKey = (ord font, text, width, 0'f32)
  gMeasureCache.withValue(key, hit): return hit[]
  if gMeasureCache.len >= TextCacheLimit: gMeasureCache.clear()
  result = textHeightRaw(canvas, font, text, width)
  gMeasureCache[key] = result

proc ellipsize*[C](canvas: var C, font: FontRole, text: string, maxWidth: float32): string =
  ## Longest prefix (on rune boundaries) that fits maxWidth with a trailing "…". Memoized: the binary
  ## search builds a layout per probe, and the same row titles are re-ellipsized on every repaint.
  mixin measureRaw
  let key: TextKey = (ord font, text, maxWidth, -1'f32)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  if maxWidth <= 0: result = ""
  elif measureRaw(canvas, font, text) <= maxWidth: result = text
  else:
    let runes = text.toRunes()
    var fitting = 0   # binary search for the longest rune prefix that still fits
    var upperBound = runes.len
    while fitting < upperBound:
      let middle = (fitting + upperBound + 1) div 2
      if measureRaw(canvas, font, $runes[0 ..< middle] & "…") <= maxWidth: fitting = middle else: upperBound = middle - 1
    result = if fitting == 0: "…" else: $runes[0 ..< fitting] & "…"
  gFitCache[key] = result

proc fitText*[C](canvas: var C, font: FontRole, text: string, width, maxHeight: float32): string =
  ## Longest rune prefix of `text` (with a trailing "…" when cut) whose wrapped layout fits maxHeight,
  ## so a long text never ends in a half-visible line. Memoized like `ellipsize`.
  mixin textHeightRaw
  let key: TextKey = (ord font, text, width, maxHeight)
  gFitCache.withValue(key, hit): return hit[]
  if gFitCache.len >= TextCacheLimit: gFitCache.clear()
  if maxHeight <= 0 or width <= 0: result = ""
  elif textHeightRaw(canvas, font, text, width) <= maxHeight: result = text
  else:
    let runes = text.toRunes()
    var fitting = 0
    var upperBound = runes.len
    while fitting < upperBound:
      let middle = (fitting + upperBound + 1) div 2
      if textHeightRaw(canvas, font, $runes[0 ..< middle] & "…", width) <= maxHeight: fitting = middle else: upperBound = middle - 1
    result = if fitting == 0: "" else: $runes[0 ..< fitting] & "…"
  gFitCache[key] = result

proc drawText*[C](canvas: var C, font: FontRole, text: string, bounds: Box, brush: Brush) =
  mixin drawTextRaw
  if text.len == 0 or bounds.w <= 0 or bounds.h <= 0: return
  drawTextRaw(canvas, font, text, bounds, brush)

proc breakingLabel*(): string = tr("Breaking")

proc tabLabel*(tab: string): string =
  ## What a tab shows: the first tab's id and the fallback name are translated, the AI's category names stay;
  ## an author page shows the name and the "×" that closes it.
  if tab == AllTab: allTabLabel()
  elif tab.isAuthorTab: trf("by {0}", clipTitle(tab.tabAuthor, 28)) & "  ×"
  else: displayCategory(tab)

proc pillWidthOf*[C](canvas: var C, font: FontRole, text: string): float32 = measure(canvas, font, text) + 16

proc drawPill*[C](canvas: var C, text: string, x, y: float32, font: FontRole, fill, textColor: Brush): float32 =
  ## Small rounded label (18 px high). Returns its width.
  mixin fillRoundedRect
  let pillWidth = pillWidthOf(canvas, font, text)
  fillRoundedRect(canvas, x, y, x + pillWidth, y + 18, 9, fill)
  drawText(canvas, font, text, Box(x: x + 8, y: y, w: pillWidth - 8, h: 18), textColor)
  pillWidth

proc drawBadge*[C](canvas: var C, text: string, x, y: float32, maxWidth: float32): float32 =
  ## Source badge: accent pill with light text. Returns the badge's width.
  mixin fillRoundedRect
  let label = ellipsize(canvas, frBadge, text, maxWidth - 14)
  let badgeWidth = measure(canvas, frBadge, label) + 14
  fillRoundedRect(canvas, x, y, x + badgeWidth, y + 18, 9, brAccent)
  drawText(canvas, frBadge, label, Box(x: x + 7, y: y, w: badgeWidth - 7, h: 18), brNew)
  badgeWidth
