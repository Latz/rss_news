## TickerWidget: the frameless, always-on-top scrolling headline window
## itself. Owns headline layout/scrolling/painting, drag-to-move and
## edge-resize, the hover-triggered hamburger menu overlay, and per-item
## "new"/"old" coloring. Feed fetching and settings persistence live in
## desktopticker.nim/fetcher.nim/config.nim; this module only knows about
## the seq[Headline] it's given and how to display/scroll it.

import std/[math, monotimes, times, tables]
import nimqt
import nimqt/[qwidget, qtimer, qpainter, qcolor, qbrush, qfont, qfontmetrics, qevent,
              qpoint, qrect, qstring, qdesktopservices, qurl, qobject, qwindow, qcursor, qscreen,
              qlabel]
import nimqt/tools/signals
import ./model
import ./tickerlayout

nimqt.init

const
  DragThresholdPx = 4
  # Fallback only, used if QScreen::refreshRate() can't be read (see
  # createTickerWidget) -- normally the timer interval is derived from the
  # widget's actual screen so it doesn't beat against a mismatched refresh
  # rate (e.g. a fixed 16ms/62.5Hz timer vs a real 60Hz display drifts in
  # and out of phase, producing periodic double/skipped repaints even
  # though the scrolled position itself, computed from real elapsed time,
  # stays numerically correct).
  DefaultTickIntervalMs = 16
  VerticalPaddingPx = 10
  HorizontalPaddingPx = 12
  ResizeBorderPx = 6
  BorderWidthPx = 2
  # Shape bounds for the hover-summary popup (see tooltipPopup below): width
  # is always TooltipWidth; height shrinks to fit short text but never
  # exceeds TooltipHeight (an exact 16:9 box) -- long summaries wrap and
  # clip rather than growing the box past that cap.
  TooltipWidth = 400
  TooltipHeight = 225
  TooltipOffsetX = 16
  TooltipOffsetY = 20
  TooltipChromePx = 11 # stylesheet padding (10px) + border (1px), per side
  TooltipMinHeight = 50 # floor so a one-word summary doesn't collapse

inheritQObject(TickerWidget, QWidget):
  var headlines: seq[Headline]
  var segments: seq[Segment]
  var totalWidth: int
  var scrollXf: float
  var pxPerSec: float
  var lastTickTime: MonoTime
  var paused: bool
  var dragging: bool
  var dragStartMouseX: cint
  var dragStartMouseY: cint
  var textY: int
  var boldFont: QFont
  var boldFontUnderlined: QFont
  var fontUnderlined: QFont
  var bgColor: QColor
  var normalColor: QColor
  var newColor: QColor
  var oldColor: QColor
  var loadingColor: QColor
  var hamburgerBgColor: QColor
  var hamburgerIconColor: QColor
  var accentColor: QColor
  var dotRadius: int
  var separatorWidth: int
  var hovering: bool
  var tooltipPopup: ptr QLabel # hover-summary popup capped at 16:9, replaces QToolTip
  var onHamburgerClick: proc(gx, gy: int) {.closure.}
  var onGeometryChanged: proc() {.closure.}
  var seenTimes: OrderedTable[string, times.Time] # key -> when first shown
  var hasLoadedOnce: bool
  var oldAfterSeconds: int # 0 disables dimming; set only in "dim" mode
  var removeAfterSeconds: int # 0 disables auto-expiry; set only in
                               # "remove" mode -- only one of this and
                               # oldAfterSeconds is ever nonzero
  var useAddedDate: bool # what oldAfterSeconds/removeAfterSeconds measure
                          # age from: true = firstSeenTime (added to the
                          # ticker), false = the headline's publishedTime
  var hoveredKey: string # "" when not hovering a headline
  var hoverPaused: bool
  var lastDebugPos: tuple[x, y: int]

  slot_defer on_tick(): tick(this)

  override paintEvent(e: ptr QPaintEvent):
    ## Redrawn on every scroll tick (see tick() below) plus whenever hover
    ## state changes. Three layers, back to front: the translucent dark
    ## background; the scrolling headline text with its "new"/"old"/hover
    ## coloring; and, only while hovering, the hamburger icon overlay.
    var p = newQPainter()
    discard p.begin(cast[ptr QPaintDevice](this))
    p.setRenderHint(Antialiasing, true)
    p.fillRect(this.rect, this.bgColor)
    if this.dragging:
      p.fillRect(newQRect(0.cint, 0.cint, this.width, BorderWidthPx.cint), this.accentColor)
      p.fillRect(newQRect(0.cint, this.height.int.cint - BorderWidthPx.cint, this.width, BorderWidthPx.cint), this.accentColor)
      p.fillRect(newQRect(0.cint, 0.cint, BorderWidthPx.cint, this.height), this.accentColor)
      p.fillRect(newQRect(this.width.int.cint - BorderWidthPx.cint, 0.cint, BorderWidthPx.cint, this.height), this.accentColor)

    # Text scrolls across the window with a fixed margin on each side --
    # the hamburger button below is an overlay drawn on top of it, not a
    # gutter the layout reserves space for.
    let contentRect = newQRect(HorizontalPaddingPx.cint, 0.cint,
                                (this.width.int - 2 * HorizontalPaddingPx).cint, this.height)
    p.setClipRect(contentRect, ReplaceClip)
    if this.segments.len == 0:
      p.setPen(this.loadingColor)
      p.drawText(contentRect, (ord(AlignVCenter) or ord(AlignHCenter)).cint, Q "Loading headlines...")
    else:
      # Computed once per paint rather than per segment -- age only ever
      # advances, so every segment can share the same "now" for this frame.
      let dimEnabled = this.oldAfterSeconds > 0
      let oldCutoff = getTime() - initDuration(seconds = this.oldAfterSeconds)
      p.setPen(this.normalColor)
      p.setBrush(newQBrush(this.normalColor))
      let y = this.textY
      let dotCy = (this.height.int div 2).float
      let w = this.totalWidth
      if w > 0:
        # Draw two consecutive copies so the loop is seamless: as the first
        # scrolls off the left edge, the second is already following it.
        # Sub-pixel (float) position, not truncated to int: at typical
        # speeds the real per-frame motion is a fraction of a pixel, and
        # rounding that to whole pixels every frame produces a visibly
        # uneven step pattern (e.g. 1,1,2,1,1,2px) no matter how precisely
        # timed the ticks are.
        for copy in 0..1:
          let baseX = HorizontalPaddingPx.float + this.scrollXf + (copy * w).float
          if baseX < this.width.float and baseX + w.float > 0:
            # Skip straight to the first segment that could be on-screen
            # instead of scanning the whole list every frame -- startX/endX
            # are monotonically increasing, so a binary search finds it and
            # the loop below can stop as soon as a segment starts past the
            # visible edge. The separatorWidth margin on loX accounts for
            # the dot drawn a bit past a segment's endX.
            let loX = (0.0 - baseX).int - this.separatorWidth
            let hiX = this.width.float - baseX
            let startIdx = firstVisibleIndex(this.segments, loX)
            for idx in startIdx ..< this.segments.len:
              let seg = this.segments[idx]
              if seg.startX.float > hiX:
                break
              # "New" takes priority over "old": an item just discovered as
              # unseen should stand out even if its publish date is stale.
              let ageTime = if this.useAddedDate: seg.headline.firstSeenTime else: seg.headline.publishedTime
              let isOld = dimEnabled and not seg.headline.isNew and ageTime < oldCutoff
              let isHovered = this.hoveredKey.len > 0 and headlineKey(seg.headline) == this.hoveredKey
              p.setPen(if seg.headline.isNew: this.newColor elif isOld: this.oldColor else: this.normalColor)
              if seg.prefixText.len > 0:
                p.setFont(if isHovered: this.boldFontUnderlined else: this.boldFont)
                p.drawText(newQPointF((baseX + seg.startX.float).cfloat, y.cfloat), Q(seg.prefixText))
              p.setFont(if isHovered: this.fontUnderlined else: this.font)
              p.drawText(newQPointF((baseX + seg.prefixEndX.float).cfloat, y.cfloat), Q(seg.displayTitle))
              let dotCx = baseX + seg.endX.float + (this.separatorWidth.float / 2.0)
              p.drawEllipse(newQPointF(dotCx.cfloat, dotCy.cfloat), this.dotRadius.cfloat, this.dotRadius.cfloat)

    # Hamburger overlay: square, as wide as the ticker is tall, painted on
    # top of the text with its own backdrop for legibility. Only while
    # hovering, so it doesn't otherwise cover any scrolling headline.
    if this.hovering:
      let hbWidth = this.height.int
      p.fillRect(newQRect(0.cint, 0.cint, hbWidth.cint, this.height), this.hamburgerBgColor)
      let lineW = (hbWidth.float * 0.5).int
      let lineGap = (hbWidth.float * 0.22).int
      let cx = hbWidth div 2
      let cy = this.height.int div 2
      for offset in [-lineGap, 0, lineGap]:
        p.fillRect(newQRect((cx - lineW div 2).cint, (cy + offset - 1).cint, lineW.cint, 2.cint), this.hamburgerIconColor)
    discard p.`end`()

  override mousePressEvent(e: ptr QMouseEvent):
    ## Only decides whether this press is starting an edge-resize (see the
    ## ResizeBorderPx check below); ordinary drag-vs-click for the rest of
    ## the window is decided later, in mouseMoveEvent, once the mouse has
    ## actually moved past DragThresholdPx.
    this.dragging = false
    let gp = e.globalPosition
    this.dragStartMouseX = gp.x.cint
    this.dragStartMouseY = gp.y.cint
    let px = e.position.x.int
    # A press in the outer few pixels on either side starts a native
    # compositor-driven resize immediately (same startSystem* mechanism as
    # the drag-move below), rather than waiting for a move threshold --
    # border grips are meant to act the instant you grab them.
    if px < ResizeBorderPx:
      this.dragging = true
      this.update()
      discard this.windowHandle().startSystemResize(newQFlags[Qt_Edge](LeftEdge))
    elif px >= this.width.int - ResizeBorderPx:
      this.dragging = true
      this.update()
      discard this.windowHandle().startSystemResize(newQFlags[Qt_Edge](RightEdge))

  override mouseMoveEvent(e: ptr QMouseEvent):
    ## Two unrelated jobs depending on whether the left button is held:
    ## with it held, this is mid-drag/resize handling; without it, this is
    ## just hover tracking (tooltip, hamburger reveal state, cursor shape)
    ## for whatever's currently under the pointer.
    if e.buttons.testFlag(LeftButton):
      if not this.dragging:
        let gp = e.globalPosition
        let dx = gp.x.cint - this.dragStartMouseX
        let dy = gp.y.cint - this.dragStartMouseY
        if abs(dx.int) > DragThresholdPx or abs(dy.int) > DragThresholdPx:
          this.dragging = true
          this.update()
          # Hands the entire drag off to the compositor natively (the same
          # mechanism every normal window's titlebar drag uses) instead of
          # us repositioning the window ourselves frame by frame. Manual
          # move()-based repositioning was tried (to make position
          # queryable/savable) but confirmed not to work at all on this
          # Wayland/KWin setup: move() has no effect on an already-mapped
          # top-level window, only startSystemMove() can actually move it --
          # and that path never reports the resulting position back
          # (confirmed via a position-polling trace). Exact drag position
          # can't be remembered here; dragging itself takes priority.
          discard this.windowHandle().startSystemMove()
    else:
      let hbWidth = this.height.int
      let px = e.position.x.int
      # Hovering an actual headline underlines it, pauses scrolling, and
      # shows a hand cursor (all applied below) so it reads as clickable.
      var newHoveredKey = ""
      if (this.hovering and px < hbWidth) or px < HorizontalPaddingPx or
         px >= this.width.int - HorizontalPaddingPx:
        this.tooltipPopup.hide()
      else:
        let seg = segmentAt(this.segments, this.totalWidth, int(this.scrollXf), px - HorizontalPaddingPx)
        if seg.headline.title.len > 0:
          this.tooltipPopup.setText(Q(seg.headline.summary))
          # Never wider/taller than the 16:9 box, but shrinks vertically for
          # text that doesn't fill it -- TooltipChromePx accounts for the
          # popup stylesheet's padding+border (10px+1px per side).
          let contentWidth = TooltipWidth - 2 * TooltipChromePx
          let textRect = newQFontMetrics(this.tooltipPopup.font()).boundingRect(
            newQRect(0.cint, 0.cint, contentWidth.cint, 10_000.cint),
            (ord(AlignLeft) or ord(AlignTop) or ord(TextWordWrap)).cint,
            Q(seg.headline.summary))
          let popupHeight = tooltipHeight(textRect.height().int, TooltipChromePx,
                                           TooltipMinHeight, TooltipHeight)
          this.tooltipPopup.setFixedSize(TooltipWidth.cint, popupHeight.cint)
          let gp = e.globalPosition
          this.tooltipPopup.move(gp.x.cint + TooltipOffsetX.cint, gp.y.cint + TooltipOffsetY.cint)
          this.tooltipPopup.show()
          newHoveredKey = headlineKey(seg.headline)
        else:
          this.tooltipPopup.hide()
      if newHoveredKey != this.hoveredKey:
        this.hoveredKey = newHoveredKey
        this.hoverPaused = newHoveredKey.len > 0
        this.update()

      if px < ResizeBorderPx or px >= this.width.int - ResizeBorderPx:
        this.setCursor(newQCursor(SizeHorCursor))
      elif newHoveredKey.len > 0:
        this.setCursor(newQCursor(PointingHandCursor))
      else:
        this.unsetCursor()

  override mouseReleaseEvent(e: ptr QMouseEvent):
    ## A release that was never a drag is a click: either on the hamburger
    ## button (only live while `hovering`) or on a headline (opens its
    ## link). A release that *was* a drag/resize instead reports the new
    ## geometry via onGeometryChanged so it can be persisted.
    if not this.dragging:
      let hbWidth = this.height.int
      let px = e.position.x.int
      if this.hovering and px < hbWidth:
        let cb = this.onHamburgerClick
        if not cb.isNil:
          let gp = e.globalPosition
          cb(gp.x.int, gp.y.int)
      elif px >= HorizontalPaddingPx and px < this.width.int - HorizontalPaddingPx:
        let seg = segmentAt(this.segments, this.totalWidth, int(this.scrollXf), px - HorizontalPaddingPx)
        if seg.headline.link.len > 0:
          discard static_QDesktopServices_openUrl(newQUrl(Q(seg.headline.link), TolerantMode))
    when defined(dtDebugPos):
      if this.dragging:
        stderr.writeLine("after drag release: pos=" & $this.pos.x.int & "," & $this.pos.y.int)
    if this.dragging:
      # Geometry just changed (moved or edge-resized). Let whoever owns
      # persistence know now, rather than only at quit -- a logout or
      # crash never gets to run quit handlers, and on logout the
      # compositor we'd need to ask may already be gone.
      let cb = this.onGeometryChanged
      if not cb.isNil:
        cb()
    this.dragging = false
    this.update()

  override enterEvent(e: ptr QEnterEvent):
    when defined(dtDebugPos):
      stderr.writeLine("enterEvent fired")
    this.hovering = true
    this.update()

  override leaveEvent(e: ptr QEvent):
    this.hovering = false
    this.hoveredKey = ""
    this.hoverPaused = false
    this.tooltipPopup.hide()
    this.unsetCursor()
    this.update()

proc rebuildSegments(this: ptr TickerWidget, resetToStart = false) =
  ## Recomputes segment positions from this.headlines against the current
  ## font. Must re-run on every font change too, not just new headlines --
  ## segment widths are font-dependent, so reusing old positions with a
  ## resized font makes headlines overlap.
  var segs: seq[Segment] = @[]
  let fontMetrics = newQFontMetrics(this.font)
  let boldFm = newQFontMetrics(this.boldFont)
  var x = 0
  var prevFeedTitle = ""
  var isFirst = true
  for h in this.headlines:
    # Only the first headline of each feed's run carries the "<feed>: "
    # prefix -- repeating it on every headline from the same feed was
    # redundant noise once feeds have more than one item.
    let showPrefix = h.feedTitle.len > 0 and (isFirst or h.feedTitle != prevFeedTitle)
    let prefixText = (if showPrefix: h.feedTitle & ": " else: "")
    prevFeedTitle = h.feedTitle
    isFirst = false
    var displayTitle = h.title
    when defined(dtDebugAge):
      let ageTime = if this.useAddedDate: h.firstSeenTime else: h.publishedTime
      displayTitle = h.title & " (" & formatAge(getTime() - ageTime) & ")"
    let prefixW = (if prefixText.len > 0: boldFm.horizontalAdvance(Q(prefixText), -1.cint).int else: 0)
    let titleW = fontMetrics.horizontalAdvance(Q(displayTitle), -1.cint).int
    segs.add(Segment(headline: h, prefixText: prefixText, displayTitle: displayTitle, startX: x,
                      prefixEndX: x + prefixW, endX: x + prefixW + titleW))
    x += prefixW + titleW + this.separatorWidth
  this.segments = segs
  this.totalWidth = x
  # A fresh feed load scrolls the first headline in from the right, same as
  # any other tick. A font-size change instead jumps straight to the start
  # of the content -- scrolling it back in from off-screen on every tweak
  # of the font size slider would be disorienting.
  this.scrollXf = (if resetToStart: 0.0 else: this.width.float)

proc setHeadlines*(this: ptr TickerWidget, feedResults: seq[FeedResult]) =
  ## Replaces the displayed headlines with a fresh fetch result, flattening
  ## all feeds into one list (skipping any that failed), marking which
  ## ones are new relative to seenTimes, stamping each with the time it
  ## was first seen (immutable once set -- a headline keeps the same
  ## firstSeenTime across every refresh it keeps appearing in), and, in
  ## "remove" mode, dropping anything old enough to auto-expire.
  var headlines: seq[Headline] = @[]
  let now = getTime()
  for feedResult in feedResults:
    if not feedResult.ok:
      continue
    for h in feedResult.items:
      var headline = h
      let key = headlineKey(h)
      # Nothing is "new" on the very first load -- there's no prior refresh
      # to be new relative to. From the second refresh on, anything not
      # already in seenTimes just appeared since last time.
      if this.seenTimes.hasKey(key):
        headline.isNew = false
        headline.firstSeenTime = this.seenTimes[key]
      else:
        headline.isNew = this.hasLoadedOnce
        headline.firstSeenTime = now
        this.seenTimes[key] = now
      if this.removeAfterSeconds > 0:
        let ageTime = if this.useAddedDate: headline.firstSeenTime else: headline.publishedTime
        if (now - ageTime) > initDuration(seconds = this.removeAfterSeconds):
          continue
      headlines.add(headline)
  this.headlines = headlines
  this.hasLoadedOnce = true
  this.rebuildSegments()
  this.update()

proc setSeenItems*(this: ptr TickerWidget, items: OrderedTable[string, times.Time]) =
  ## Restores "seen before" history (with first-seen times) persisted from
  ## a previous run. Treated the same as having already loaded once: the
  ## next refresh only marks genuinely-unseen items as new, not everything.
  this.seenTimes = items
  this.hasLoadedOnce = true

proc getSeenItems*(this: ptr TickerWidget): OrderedTable[string, times.Time] =
  this.seenTimes

proc setOldAfterSeconds*(this: ptr TickerWidget, seconds: int) =
  ## 0 disables the dimming entirely. Only meaningful in "dim" mode --
  ## "remove" mode auto-expires old items instead (see removeAfterSeconds),
  ## so the caller passes 0 here in that mode.
  this.oldAfterSeconds = seconds

proc setRemoveAfterSeconds*(this: ptr TickerWidget, seconds: int) =
  ## 0 disables auto-expiry entirely. Only meaningful in "remove" mode --
  ## the caller passes 0 here in "dim" mode (see setOldAfterSeconds).
  ## Unlike the old fetch-time age filter this replaces, this can measure
  ## age from firstSeenTime (when the item first appeared in the ticker)
  ## instead of the feed's own publish date -- see setAgeBasis.
  this.removeAfterSeconds = seconds

proc setAgeBasis*(this: ptr TickerWidget, useAdded: bool) =
  ## Selects what oldAfterSeconds/removeAfterSeconds measure age from:
  ## true = firstSeenTime (date added to the ticker), false = the
  ## headline's own publishedTime (date published) -- user-selectable in
  ## Settings, see config.nim's ageBasis.
  this.useAddedDate = useAdded
  this.update()

proc setMaxItemsPerFeed*(this: ptr TickerWidget, maxItems: int) =
  ## Trims already-loaded headlines down to maxItems per feed, per
  ## contiguous run of matching feedTitle (headlines are grouped by feed,
  ## already newest-first within each feed, since fetcher.nim lays them out
  ## that way). Can only shrink what's currently shown -- raising the limit
  ## takes effect on the next actual fetch, since older items beyond the
  ## previous limit were never fetched in the first place.
  if maxItems <= 0:
    return
  var trimmed: seq[Headline] = @[]
  var prevFeedTitle = ""
  var countInRun = 0
  for i, h in this.headlines:
    if i == 0 or h.feedTitle != prevFeedTitle:
      countInRun = 0
    if countInRun < maxItems:
      trimmed.add(h)
      inc countInRun
    prevFeedTitle = h.feedTitle
  if trimmed.len == this.headlines.len:
    return
  this.headlines = trimmed
  this.rebuildSegments()
  this.update()

proc setPaused*(this: ptr TickerWidget, paused: bool) =
  this.paused = paused

proc isPaused*(this: ptr TickerWidget): bool =
  this.paused

proc setScrollSpeed*(this: ptr TickerWidget, pxPerSec: int) =
  this.pxPerSec = pxPerSec.float

proc setClickThrough*(this: ptr TickerWidget, clickThrough: bool) =
  this.setAttribute(WA_TransparentForMouseEvents, clickThrough)

proc setAlwaysOnTop*(this: ptr TickerWidget, alwaysOnTop: bool) =
  # Changing a window flag on an already-visible widget hides it under Qt
  # until show() is called again -- needed here since this can be toggled
  # live from the menu, not just set once before the initial show().
  this.setWindowFlag(WindowStaysOnTopHint, alwaysOnTop)
  this.show()

proc setOnHamburgerClicked*(this: ptr TickerWidget, callback: proc(globalX, globalY: int) {.closure.}) =
  this.onHamburgerClick = callback

proc setOnGeometryChanged*(this: ptr TickerWidget, callback: proc() {.closure.}) =
  ## Fires after a drag-move or edge-resize finishes.
  this.onGeometryChanged = callback

proc windowX*(this: ptr TickerWidget): int =
  this.pos.x.int

proc windowY*(this: ptr TickerWidget): int =
  this.pos.y.int

proc windowWidth*(this: ptr TickerWidget): int =
  this.width.int

proc setTickerFont*(this: ptr TickerWidget, family: string, pointSize: int) =
  ## Applies a new font and re-derives everything sized off it: window
  ## height (tall enough for the glyphs plus padding, not a fixed
  ## constant), the text baseline, the bold variant used for the feed-name
  ## prefix, and the separator dot's size -- then relays out the current
  ## headlines against the new metrics.
  var font = newQFont()
  if family.len > 0:
    font.setFamily(Q(family))
  font.setPointSize(pointSize.cint)
  this.setFont(font)
  var boldFont = newQFont(font)
  boldFont.setBold(true)
  this.boldFont = boldFont
  # Cached here rather than built per-frame in paintEvent's hover path.
  var underlineFont = newQFont(font)
  underlineFont.setUnderline(true)
  this.fontUnderlined = underlineFont
  var bfu = newQFont(boldFont)
  bfu.setUnderline(true)
  this.boldFontUnderlined = bfu
  let fontMetrics = newQFontMetrics(font)
  let ascent = fontMetrics.ascent().int
  let descent = fontMetrics.descent().int
  # Built from ascent/descent (the glyph box) rather than fm.height(),
  # which on Qt includes an extra leading pixel that made the padding
  # split unevenly (e.g. 5px top / 6px bottom) instead of symmetric.
  let newHeight = ascent + descent + VerticalPaddingPx
  this.textY = ascent + (VerticalPaddingPx div 2)
  this.resize(this.width, newHeight.cint)
  # Headline separator: a hand-drawn dot rather than a font glyph, since
  # the actual "·" character renders too small/subtle to read as a
  # deliberate delimiter at typical ticker font sizes.
  this.dotRadius = max(3, ascent div 4)
  let dotGapPad = max(6, ascent div 2)
  this.separatorWidth = dotGapPad * 2 + this.dotRadius * 2
  this.rebuildSegments(resetToStart = true)
  this.update()

proc setTickerWidth*(this: ptr TickerWidget, width: int) =
  this.resize(width.cint, this.height)

proc tick(this: ptr TickerWidget) =
  ## Advances the scroll position by elapsed real time (not a fixed
  ## per-tick pixel amount, so speed stays correct regardless of the
  ## actual frame rate) and repaints. Runs on the QTimer started in
  ## createTickerWidget below, at TickIntervalMs, for as long as the
  ## widget exists -- when paused/hover-paused it still updates
  ## lastTickTime each call (so elapsed time doesn't pile up while
  ## stopped) but skips moving the text and repainting.
  let now = getMonoTime()
  let elapsedMs = (now - this.lastTickTime).inMilliseconds.float
  this.lastTickTime = now
  when defined(dtDebugTiming):
    stderr.writeLine($elapsedMs)
  when defined(dtDebugPos):
    let curPos = (x: this.pos.x.int, y: this.pos.y.int)
    if curPos != this.lastDebugPos:
      stderr.writeLine("pos changed: " & $curPos.x & "," & $curPos.y)
      this.lastDebugPos = curPos
  if this.paused or this.hoverPaused or this.totalWidth <= 0:
    return
  this.scrollXf -= this.pxPerSec * elapsedMs / 1000.0
  if this.scrollXf <= -this.totalWidth.float:
    this.scrollXf += this.totalWidth.float
  this.update()

proc createTickerWidget*(x, y, width, height: int): ptr TickerWidget =
  ## Builds the ticker window: frameless, translucent, always-on-top-flagged
  ## (actual always-on-top enforcement happens later via setAlwaysOnTop,
  ## since that's a user setting), and starts the scroll timer. `height` is
  ## only a placeholder -- the caller is expected to call setTickerFont
  ## right after this, which resizes to the font-derived height.
  result = newTickerWidget()
  result.setWindowTitle(Q "DesktopTicker")
  result.setWindowFlag(Tool, true)
  result.setWindowFlag(FramelessWindowHint, true)
  result.setWindowFlag(WindowStaysOnTopHint, true)
  result.setAttribute(WA_TranslucentBackground, true)
  result.setMouseTracking(true)
  result.resize(width.cint, height.cint)
  result.move(x.cint, y.cint)
  result.pxPerSec = 80.0
  result.lastTickTime = getMonoTime()
  # Fixed constants, built once here rather than per-frame in paintEvent.
  result.bgColor = newQColor(20, 20, 20, 190)
  result.normalColor = newQColor(240, 240, 240)
  result.newColor = newQColor(230, 60, 60)
  result.oldColor = newQColor(130, 130, 130)
  result.loadingColor = newQColor(200, 200, 200)
  result.hamburgerBgColor = newQColor(20, 20, 20, 220)
  result.hamburgerIconColor = newQColor(220, 220, 220, 230)
  result.accentColor = newQColor(64, 156, 255)

  # Popup replacing QToolTip for the hover summary, capped at 16:9 --
  # QToolTip auto-sizes to its text with no shape control, so a real
  # top-level widget is built once here (shown/moved/resized/hidden per
  # hover in mouseMoveEvent/leaveEvent) instead.
  result.tooltipPopup = newQLabel()
  result.tooltipPopup.setWindowFlag(ToolTip, true)
  result.tooltipPopup.setWindowFlag(FramelessWindowHint, true)
  result.tooltipPopup.setWindowFlag(WindowStaysOnTopHint, true)
  result.tooltipPopup.setWindowFlag(WindowDoesNotAcceptFocus, true)
  result.tooltipPopup.setAttribute(WA_TransparentForMouseEvents, true)
  result.tooltipPopup.setWordWrap(true)
  result.tooltipPopup.setAlignment(newQFlags[Qt_AlignmentFlag]([AlignLeft, AlignTop]))
  result.tooltipPopup.setFixedSize(TooltipWidth.cint, TooltipHeight.cint)
  result.tooltipPopup.setStyleSheet(Q"""
    QLabel {
      background-color: rgba(20, 20, 20, 230);
      color: rgb(240, 240, 240);
      border: 1px solid rgba(64, 156, 255, 160);
      padding: 10px;
    }
  """)

  # Match the timer to the widget's actual screen refresh rate rather than
  # assuming 60Hz -- see the DefaultTickIntervalMs comment above.
  let refreshHz = result.screen().refreshRate().float
  let intervalMs = (if refreshHz > 1.0: max(1, round(1000.0 / refreshHz).int)
                     else: DefaultTickIntervalMs)

  let timer = newQTimer(cast[ptr QObject](result))
  timer.setTimerType(PreciseTimer)
  connect(cast[ptr QObject](timer), SIGNAL "timeout()", cast[ptr QObject](result), SLOT "on_tick()")
  timer.start(intervalMs.cint)

nimqt.insertAllSlotImplementations
