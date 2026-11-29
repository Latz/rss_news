## GlanceNews - ambient single-headline RSS widget (Linux, GTK 4 + Cairo/Pango).
## The window is a borderless, transparent toplevel; the translucent dark tint, the rim and the content are drawn
## with Cairo. The headline logic (cluster, selection, animation timing) is shared with Windows (../../common).
import std/[strutils, monotimes, times, tables, os]
import gtk4, pangoextra, x11win
import feedlink, feedbackend
import types, anim, selection, feeds, config, daemonfeed, theme, sysdark, layout, settings, settingsdlg, impressions

const
  TIMER_ANIM = 1
  TIMER_ROTATE = 2
  TIMER_RESUME = 3
  TIMER_REFRESH = 4
  TIMER_PLACE = 5
  TIMER_THEME = 6
  Radius = 8.0
  AppId = "de.latz.glancenews"
  CssText = """
window.glance { background: transparent; }
popover.glance contents { padding: 4px; }
popover.glance button { padding: 3px 10px; min-height: 0; }
"""

type
  UiMsg = enum umFetched, umFeedLink
  Menu = enum mnPin, mnNext, mnOpen, mnRefresh, mnSettings, mnQuit

var
  cfg = DefaultSettings            ## settings of glancenews.conf
  seen: SeenStore                  ## shown headlines, kept across restarts (glancenews.seen)
  seenDirty = false
  pal = DarkPalette                ## colours of the system theme in use (see applyTheme)
  window, area, menu, pinBtn, statusLbl: pointer
  quit = false
  st = WidgetState(isPinnedTop: true, rotationIntervalSec: 30, currentIndex: -1)
  prevItem, curItem: HeadlineItem
  morphStart: int64
  morphing = false
  expandP = 0.0
  expandDir = 0
  lastTick: int64
  animOn = false
  btnHot = false
  baseX, baseY = 0              ## X11: top-left of the collapsed widget (X pixels)
  flipUp = false                ## near the bottom of the work area the widget expands upwards
  lastY = 0                     ## window top (X pixels) the layout last asked for
  lastH = 0                     ## window height (X pixels) the layout last asked for
  placedAt = 0'i64              ## tick of the first placement (the window manager needs a moment to apply it)
  fullWin = false               ## X11 + compositor: the window keeps its full height, only the drawing grows
  placed = false                ## the saved/default position was applied (X11)
  pressed = false
  dragMoved = false
  pressX, pressY = 0.0
  feedList: seq[FeedSource]
  own: OwnFetch                    ## own fetching: feedcore fetcher state (feedstate.json in the app dir)
  fetching = false
  daemonItems: seq[HeadlineItem]   ## everything read from feeds.db so far (merged and aged by mergeClusters)
  feedStatus = ""                  ## which way fetches, from the feedlink thread
  timers: Table[int, cuint]

let startTime = getMonoTime()

proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}

proc nowUnix(): int64 = getTime().toUnix
proc tick(): int64 = (getMonoTime() - startTime).inMilliseconds

# ------------------------------------------------------------------ helpers

proc placeholder(): HeadlineItem =
  HeadlineItem(title: (if fetching: "Lade Nachrichten …" else: "Keine Nachrichten (feeds.txt prüfen)"),
               publisher: "GlanceNews", pubTime: 0, priority: plLow, publishers: @["GlanceNews"])

proc ageText(t: int64): string =
  if t <= 0: return ""
  let m = (nowUnix() - t) div 60
  if m < 1: " • gerade eben"
  elif m < 60: " • vor " & $m & "m"
  elif m < 48 * 60: " • vor " & $(m div 60) & "h"
  else: " • vor " & $(m div 1440) & "d"

proc metaOf(it: HeadlineItem): string = it.publisher & ageText(it.pubTime)

type
  Rgba = tuple[r, g, b, a: float]
  Rect = tuple[left, top, right, bottom: float]

proc col(r, g, b, a: float): Rgba = (r, g, b, a)

proc accentColor(p: PriorityLevel): Rgba =
  case p
  of plBreaking: col(1.0, 0.40, 0.15, 1)
  of plHigh: col(0.25, 0.55, 1.0, 1)
  else: col(0.60, 0.60, 0.64, 1)

proc heightDip(): float = heightAt(expandP)

proc winOff(): float =
  ## Compositing: the window is tall enough for both directions and never changes its geometry (a resize would
  ## show the old picture for a frame). The header slot is always at the same place (H1 - H0 from the window top);
  ## the content grows down from it, or up from it when flipped.
  if fullWin: contentTop(flipUp, heightDip()) else: 0.0

proc popOff(): float = popoverOffset(flipUp)

proc btnRect(): Rect = buttonBox(flipUp)

proc syncBase(): float =
  ## X11: picks up where the window manager left the window (after a drag); returns the monitor scale.
  ## Only valid while no move is pending (the window manager applies our moves asynchronously): call it when
  ## hovering starts or ends, not during the animation.
  let wa = x11WorkArea(window)
  let sf = if wa.ok: wa.scale else: 1
  let p = x11Pos(window)
  if p.ok and placed and lastH > 0:
    baseX = p.x
    baseY = if fullWin: baseFromTall(p.y, sf)
            else: baseFromWindow(p.y, lastH, H0 * sf, flipUp)
    lastY = p.y
  sf.float

proc saveWindowState() =
  # GTK 4 gives a client no window position (Wayland); only the pin choice is remembered there.
  if placed: saveState(SavedState(x: baseX, y: baseY, pinned: st.isPinnedTop, valid: true))
  else: saveState(SavedState(x: 0, y: 0, pinned: st.isPinnedTop, valid: false))

proc setPinned(on: bool) =
  st.isPinnedTop = on
  x11SetAbove(window, on)

# ------------------------------------------------------------------ timers and UI-thread messages

proc killTimer(id: int) =
  if id in timers:
    discard g_source_remove(timers[id])
    timers.del id

var timerHandler: proc (id: int) {.nimcall.}

proc timerCallback(data: pointer): gboolean {.cdecl.} =
  timerHandler(cast[int](data))
  TrueC     # killTimer removes the one-shot ones

proc setTimer(id, ms: int) =
  killTimer(id)
  timers[id] = g_timeout_add(ms.cuint, timerCallback, cast[pointer](id))

var uiHandler: proc (m: UiMsg) {.nimcall.}

proc uiCallback(data: pointer): gboolean {.cdecl.} =
  let m = cast[int](data) - 1
  if m >= ord(UiMsg.low) and m <= ord(UiMsg.high): uiHandler(UiMsg(m))
  FalseC

proc postUi(m: UiMsg) =
  ## Callable from any thread.
  discard g_idle_add(uiCallback, cast[pointer](ord(m) + 1))

proc uiNotify(target: int, msg: uint32) {.nimcall, gcsafe.} =
  discard target
  postUi(UiMsg(msg))

proc openUrl(u: string) =
  if u.startsWith("http://") or u.startsWith("https://"):
    discard g_app_info_launch_default_for_uri(u.cstring, nil, nil)

# ------------------------------------------------------------------ rendering

proc setSource(cr: pointer, c: Rgba, alpha = 1.0) =
  cairo_set_source_rgba(cr, c.r, c.g, c.b, c.a * alpha)

proc roundedPath(cr: pointer, l, t, r, b, rad: float) =
  const Pi = 3.14159265358979
  cairo_new_sub_path(cr)
  cairo_arc(cr, r - rad, t + rad, rad, -Pi / 2, 0)
  cairo_arc(cr, r - rad, b - rad, rad, 0, Pi / 2)
  cairo_arc(cr, l + rad, b - rad, rad, Pi / 2, Pi)
  cairo_arc(cr, l + rad, t + rad, rad, Pi, 3 * Pi / 2)
  cairo_close_path(cr)

proc fillRounded(cr: pointer, l, t, r, b, rad: float, c: Rgba, alpha = 1.0) =
  roundedPath(cr, l, t, r, b, rad)
  setSource(cr, c, alpha)
  cairo_fill(cr)

proc strokeRounded(cr: pointer, l, t, r, b, rad: float, c: Rgba) =
  roundedPath(cr, l, t, r, b, rad)
  setSource(cr, c)
  cairo_set_line_width(cr, 1)
  cairo_stroke(cr)

proc fillRect(cr: pointer, l, t, r, b: float, c: Rgba) =
  cairo_rectangle(cr, l, t, r - l, b - t)
  setSource(cr, c)
  cairo_fill(cr)

proc makeLayout(cr: pointer, s: string, px: float, bold: bool, w, h: float, center = false, lines = 0): pointer =
  result = pango_cairo_create_layout(cr)
  let fd = pango_font_description_new()
  pango_font_description_set_family(fd, "Sans")
  pango_font_description_set_weight(fd, if bold: PangoWeightBold else: PangoWeightNormal)
  pango_font_description_set_absolute_size(fd, px * PangoScale)
  pango_layout_set_font_description(result, fd)
  pango_font_description_free(fd)
  pango_layout_set_text(result, s.cstring, s.len.cint)
  if w > 0:
    pango_layout_set_width(result, cint(w * PangoScale))
    pango_layout_set_wrap(result, PangoWrapWordChar)
    pango_layout_set_ellipsize(result, PangoEllipsizeEnd)
    if lines > 0: pango_layout_set_height(result, cint(-lines))   # negative = at most that many lines
    elif h > 0: pango_layout_set_height(result, cint(h * PangoScale))
    if center: pango_layout_set_alignment(result, PangoAlignCenter)

proc drawText(cr: pointer, s: string, px: float, bold: bool, x, y, w, h: float, c: Rgba, alpha: float,
              vcenter = false, center = false, lines = 0) =
  if s.len == 0: return
  let lay = makeLayout(cr, s, px, bold, w, h, center, lines)
  var pw, ph: cint
  pango_layout_get_pixel_size(lay, addr pw, addr ph)
  setSource(cr, c, alpha)
  cairo_move_to(cr, x, if vcenter: y + (h - ph.float) / 2 else: y)
  pango_cairo_show_layout(cr, lay)
  g_object_unref(lay)

proc textWidth(cr: pointer, s: string, px: float, bold: bool): float =
  let lay = makeLayout(cr, s, px, bold, 0, 0)
  var pw, ph: cint
  pango_layout_get_pixel_size(lay, addr pw, addr ph)
  g_object_unref(lay)
  pw.float

proc drawHeader(cr: pointer, it: HeadlineItem, dy, alpha: float) =
  if alpha <= 0.001: return
  drawText(cr, it.title, 14, true, 16, 7 + dy, WinW - 28, 40, pal.ink, alpha, lines = 2)
  drawText(cr, metaOf(it), 10.5, false, 16, 49 + dy, WinW - 28, 16, pal.meta, alpha)

proc drawCallback(areaW: pointer, cr: pointer, width, height: cint, data: pointer) {.cdecl.} =
  discard areaW; discard width; discard data
  let h = heightDip()
  let white = col(1, 1, 1, 1)
  # clear to transparent, then the tint: the compositor shows the desktop through it
  cairo_set_operator(cr, CairoOperatorSource)
  cairo_set_source_rgba(cr, 0, 0, 0, 0)
  cairo_paint(cr)
  cairo_set_operator(cr, CairoOperatorOver)
  cairo_translate(cr, 0, winOff())
  fillRounded(cr, 0, 0, WinW, h, Radius, (pal.tint.r, pal.tint.g, pal.tint.b, 0.88))
  cairo_save(cr)
  roundedPath(cr, 0, 0, WinW, h, Radius)
  cairo_clip(cr)
  fillRect(cr, Radius, 1, WinW - Radius, 2, pal.specular)

  let shown = if st.currentIndex in 0 ..< st.headlines.len: curItem else: placeholder()
  fillRect(cr, 0, 10, 3, h - 10, accentColor(shown.priority))

  # header with morph
  let hy = if flipUp: h - H0 else: 0.0   # header offset: at the bottom edge when flipped
  cairo_save(cr)
  cairo_rectangle(cr, 4, hy, WinW - 4, H0)
  cairo_clip(cr)
  if morphing:
    let t = clamp01(float32(tick() - morphStart) / float32(MorphMs))
    let e = easeOutCubic(t).float
    drawHeader(cr, prevItem, hy - SlidePx.float * e, 1 - e)
    drawHeader(cr, shown, hy + SlidePx.float * (1 - e), e)
  else:
    drawHeader(cr, shown, hy, 1)
  cairo_restore(cr)

  # popover content
  if expandP > 0.02:
    let a = clamp01(float32((expandP - 0.1) / 0.9)).float
    cairo_save(cr)
    let o = popOff()
    cairo_rectangle(cr, 4, H0 - 2 + o, WinW - 4, h - H0 + 2)
    cairo_clip(cr)
    fillRounded(cr, 10, 66 + o, WinW - 10, 118 + o, 10, pal.glass)
    strokeRounded(cr, 10.5, 66.5 + o, WinW - 10.5, 117.5 + o, 10, pal.rim)
    drawText(cr, shown.summary, 11.5, false, 18, 71 + o, WinW - 36, 44, pal.summary, a)
    var x = 16.0
    let b = btnRect()
    for i, p in shown.publishers:
      if i >= 3: break
      let w = textWidth(cr, p, 10, false) + 18
      if x + w > b.left - 6: break
      fillRounded(cr, x, 124 + o, x + w, 144 + o, 10, pal.glass)
      strokeRounded(cr, x + 0.5, 124.5 + o, x + w - 0.5, 143.5 + o, 10, pal.rim)
      drawText(cr, p, 10, false, x, 124 + o, w, 20, pal.pillText, a, vcenter = true, center = true)
      x += w + 6
    fillRounded(cr, b.left, b.top, b.right, b.bottom, 12, accentColor(plHigh), a * (if btnHot: 1.0 else: 0.82))
    drawText(cr, "Read More", 10.5, true, b.left, b.top, b.right - b.left, b.bottom - b.top, white, a,
             vcenter = true, center = true)
    cairo_restore(cr)
  cairo_restore(cr)
  strokeRounded(cr, 0.5, 0.5, WinW - 0.5, h - 0.5, Radius, pal.rim)

proc applyLayout() =
  let h = heightDip()
  if placed:
    # a dragged window is tracked at once; its geometry never changes by our hand, so there is no pending move
    if fullWin and tick() - placedAt > 500: discard syncBase()
    # X11: expanded, the widget would leave the work area at the bottom: grow upwards (header stays put) if
    # there is room; the window manager only ever keeps the top-left corner, so the window is moved with it
    let wa = x11WorkArea(window)
    if wa.ok:
      let sf = wa.scale
      flipUp = flipsUp(baseY, H1 * sf, H0 * sf, wa.area.top, wa.area.bottom)
      let tall = tallWindow(baseY, sf)
      let hpx = if fullWin: tall.height else: int(h * sf.float + 0.5)
      let y = if fullWin: tall.y else: windowTop(baseY, hpx, H0 * sf, flipUp, wa.area.top, wa.area.bottom)
      # one request for position and size; with the tall compositing window it is only sent once
      if hpx != lastH or y != lastY:
        lastH = hpx
        lastY = y
        x11MoveResize(window, baseX, y, WinW * sf, hpx)
      if fullWin:   # the transparent rest of the window must not catch the pointer
        x11SetInputRect(window, 0, int(winOff() * sf.float), WinW * sf, int(h * sf.float + 0.5), sf)
  if not placed:   # under X11 the window is sized by Xlib above (one request with the position), not by GTK
    gtk_widget_set_size_request(area, WinW.cint, cint(h + 0.5))
  gtk_widget_queue_draw(area)

proc ensureAnim() =
  applyLayout()
  if not animOn:
    animOn = true
    lastTick = tick()
    setTimer(TIMER_ANIM, 16)

proc onAnimTick() =
  let now = tick()
  let dt = float32(now - lastTick)
  lastTick = now
  var active = false
  if morphing:
    if now - morphStart >= MorphMs: morphing = false else: active = true
  if expandDir != 0:
    expandP = clamp01(float32(expandP) + float32(expandDir) * dt / float32(ExpandMs)).float
    if (expandDir > 0 and expandP >= 1) or (expandDir < 0 and expandP <= 0): expandDir = 0
    else: active = true
  applyLayout()
  if not active:
    killTimer(TIMER_ANIM)
    animOn = false

# ------------------------------------------------------------------ headline logic

proc showIndex(idx: int, animate: bool) =
  if idx < 0 or idx >= st.headlines.len: return
  prevItem = if st.currentIndex in 0 ..< st.headlines.len: curItem else: placeholder()
  st.currentIndex = idx
  inc st.headlines[idx].impressionCount
  st.headlines[idx].lastShownTimestamp = nowUnix()
  curItem = st.headlines[idx]
  seen.remember(curItem)
  seenDirty = true
  morphing = animate
  morphStart = tick()
  ensureAnim()

proc nextHeadline() =
  if st.headlines.len == 0: return
  let n = pickNext(st.headlines, st.currentIndex, nowUnix())
  if n != st.currentIndex or st.headlines.len == 1: showIndex(n, n != st.currentIndex)

proc saveSeenIfDirty() =
  if seenDirty:
    saveSeen(seen, nowUnix())
    seenDirty = false

proc startRotation() =
  setTimer(TIMER_ROTATE, st.rotationIntervalSec * 1000)

proc notifyFetched(context: int) {.nimcall, gcsafe.} =
  ## Runs on the fetch thread: only wakes the UI thread.
  discard context
  {.cast(gcsafe).}:
    postUi(umFetched)

proc startFetch(manual = false) =
  ## `manual`: refresh now, whatever the per-feed schedule says.
  if fetching: return
  fetching = startOwnFetch(own, feedList, cfg.refreshMin, manual, notifyFetched, 0)

proc applyItems(fresh: seq[HeadlineItem]) =
  ## Replaces the shown set (keeping impression counts and the current headline where it survives).
  var fresh = fresh
  if fresh.len > 0:
    let curId = if st.currentIndex in 0 ..< st.headlines.len: st.headlines[st.currentIndex].id else: ""
    for it in fresh.mitems: seen.recall(it)
    st.headlines = fresh
    st.currentIndex = -1
    for i, it in st.headlines:
      if it.id == curId: st.currentIndex = i
    if st.currentIndex < 0:
      showIndex(pickNext(st.headlines, -1, nowUnix()), true)
    else:
      curItem = st.headlines[st.currentIndex]
      gtk_widget_queue_draw(area)
  else:
    gtk_widget_queue_draw(area)
  discard malloc_trim(0)

proc applyFetched() =
  let (ready, fresh) = collectOwnFetch(own, feedList, nowUnix())
  if not ready: return
  fetching = false
  applyItems(fresh)

proc onFeedLink() =
  ## Events of the feedlink thread: which way is active, new articles from the daemon, feed-list changes.
  while true:
    let (ok, ev) = linkPoll()
    if not ok: break
    feedStatus = ev.status
    if ev.feedsChanged and adoptDaemonFeeds(feedList, ev.feeds): saveFeeds(feedList, feedDaemonNever())
    if ev.modeChanged and ev.mode == fmBuiltin: startFetch(manual = true)   # the own fetching takes over
    # the Linux daemon writes no feeds.db: the pulled articles come with the event
    if ev.newData:
      daemonItems.add toHeadlines(ev.articles, nowUnix(), feedList)
      applyItems(mergeClusters(daemonItems, nowUnix()))
      linkAck(ev.upTo)   # the items are in memory: acknowledge exactly that far

# ------------------------------------------------------------------ window

proc updateMenu() =
  gtk_button_set_label(pinBtn, if st.isPinnedTop: "✓ Pin on top".cstring else: "Pin on top".cstring)
  gtk_label_set_text(statusLbl, feedStatus.cstring)
  gtk_widget_set_visible(statusLbl, if feedStatus.len > 0: TrueC else: FalseC)

proc showMenu(x, y: float) =
  updateMenu()
  var r = GdkRectangle(x: x.cint, y: y.cint, width: 1, height: 1)
  gtk_popover_set_pointing_to(menu, addr r)
  gtk_popover_popup(menu)

proc applyTheme(force = false) =
  ## Follows the desktop's light/dark choice (polled: the desktops announce it in different ways).
  let dark = case cfg.theme
             of tmSystem: systemDark()
             of tmDark: true
             of tmLight: false
  if not force and dark == pal.dark: return
  pal = paletteFor(dark)
  let settings = gtk_settings_get_default()
  if settings != nil:
    # GTK 4.20+ takes the scheme from gtk-interface-color-scheme (which then wins over the older flag): set both so
    # the menu and the settings window follow the choice, also when it differs from the desktop's
    g_object_set(settings, "gtk-application-prefer-dark-theme", dark.cint, nil)
    g_object_set(settings, "gtk-interface-color-scheme", (if dark: GtkInterfaceColorSchemeDark else: 3.cint), nil)
  if area != nil: gtk_widget_queue_draw(area)

proc linkConfig(): LinkConfig =
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: appDir(), intervalMinutes: cfg.refreshMin, maxAgeDays: 0,
             setting: (if feedDaemonNever(): dsNever else: dsAuto), feeds: toEntries(feedList),
             hwnd: 0, msg: uint32(ord(umFeedLink)), notify: uiNotify)

proc settingsSaved(s: Settings, feedsText: string, never: bool) =
  let newList = parseFeedLines(feedsText)
  let listChanged = newList != feedList
  let relink = listChanged or never != feedDaemonNever() or s.refreshMin != cfg.refreshMin
  cfg = s
  saveSettings(s)
  st.rotationIntervalSec = s.rotateSec
  if not st.isHovered: startRotation()
  setTimer(TIMER_REFRESH, s.refreshMin * 60_000)
  applyTheme(force = true)
  if listChanged:
    feedList = newList
    var kept: seq[HeadlineItem]    # stories of removed feeds go (daemon mode keeps them in memory)
    for it in daemonItems:
      for f in feedList:
        if f.name == it.publisher: kept.add it; break
    daemonItems = kept
    applyItems(mergeClusters(daemonItems, nowUnix()))
    if feedList.len == 0:           # nothing left to show
      st.headlines = @[]
      st.currentIndex = -1
      curItem = placeholder()
      gtk_widget_queue_draw(area)
  if listChanged or never != feedDaemonNever(): saveFeeds(feedList, never)
  if relink:
    restartLink(linkConfig())
    if listChanged: linkSetFeeds(toEntries(feedList))

proc showSettings() =
  var text = ""
  for f in feedList: text.add f.name & " | " & f.url & "\n"
  openSettings(window, cfg, text, feedDaemonNever(), settingsSaved)

proc menuClicked(btn: pointer, data: pointer) {.cdecl.} =
  discard btn
  gtk_popover_popdown(menu)
  case Menu(cast[int](data))
  of mnPin:
    setPinned(not st.isPinnedTop)
    saveWindowState()
  of mnNext: nextHeadline()
  of mnOpen:
    if st.currentIndex in 0 ..< st.headlines.len: openUrl(st.headlines[st.currentIndex].url)
  of mnRefresh:
    if linkBuiltinActive(): startFetch(manual = true) else: linkRefresh()
  of mnSettings: showSettings()
  of mnQuit: gtk_window_close(window)

proc onMove(x, wy: float, controller: pointer) =
  let y = wy - winOff()   # content coordinates (the window may be taller than the content)
  if not st.isHovered:
    st.isHovered = true
    killTimer(TIMER_ROTATE)
    killTimer(TIMER_RESUME)
    if placed and not animOn: discard syncBase()
    expandDir = 1
    ensureAnim()
  let b = btnRect()
  let hot = expandP > 0.5 and x >= b.left and x <= b.right and y >= b.top and y <= b.bottom
  if hot != btnHot:
    btnHot = hot
    gtk_widget_set_cursor_from_name(area, if hot: "pointer".cstring else: nil)
    gtk_widget_queue_draw(area)
  if pressed and not dragMoved and (abs(x - pressX) > 3 or abs(y - pressY) > 3):
    dragMoved = true
    pressed = false
    let surface = gtk_native_get_surface(gtk_widget_get_native(area))
    gdk_toplevel_begin_move(surface, gtk_event_controller_get_current_event_device(controller), 1, x, wy,
                            gtk_event_controller_get_current_event_time(controller))

proc motionCb(c: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard data
  onMove(x, y, c)
proc enterCb(c: pointer, x, y: cdouble, data: pointer) {.cdecl.} =
  discard data
  onMove(x, y, c)

proc leaveCb(c: pointer, data: pointer) {.cdecl.} =
  discard data
  if not st.isHovered: return
  st.isHovered = false
  btnHot = false
  gtk_widget_set_cursor_from_name(area, nil)
  expandDir = -1
  setTimer(TIMER_RESUME, 2000)
  if placed and not animOn:
    discard syncBase()
    saveWindowState()
  ensureAnim()

proc pressedCb(g: pointer, nPress: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard nPress; discard data
  case gtk_gesture_single_get_current_button(g)
  of 1:
    pressed = true
    dragMoved = false
    pressX = x
    pressY = y
  of 3: showMenu(x, y)
  else: discard

proc releasedCb(g: pointer, nPress: cint, x, y: cdouble, data: pointer) {.cdecl.} =
  discard nPress; discard y; discard data
  if gtk_gesture_single_get_current_button(g) == 1 and pressed:
    pressed = false
    if st.currentIndex in 0 ..< st.headlines.len: openUrl(st.headlines[st.currentIndex].url)

proc closeRequested(w: pointer, data: pointer): gboolean {.cdecl.} =
  discard data
  killTimer(TIMER_ANIM)
  killTimer(TIMER_ROTATE)
  killTimer(TIMER_RESUME)
  killTimer(TIMER_REFRESH)
  killTimer(TIMER_THEME)
  killTimer(TIMER_PLACE)
  if placed and not animOn: discard syncBase()
  stopLink()   # the thread only; the daemon keeps serving GlanceNews
  saveWindowState()
  saveSeenIfDirty()
  quit = true
  FalseC

proc placeWindow() =
  ## X11, once the window is mapped: saved position (if it is still on the screen) or the top-right corner.
  let wa = x11WorkArea(window)
  if not wa.ok:
    if x11Unavailable(): killTimer(TIMER_PLACE)   # Wayland: the compositor places the window
    return
  killTimer(TIMER_PLACE)
  let sf = wa.scale
  let saved = loadState()
  let a = wa.area
  baseX = a.right - int(WinW * sf.float) - 24 * sf
  baseY = a.top + 24 * sf
  if saved.valid and saved.x >= a.left and saved.x < a.right - 40 and saved.y >= a.top and saved.y < a.bottom - 40:
    baseX = saved.x
    baseY = saved.y
  placed = true
  placedAt = tick()
  fullWin = gdk_display_is_composited(gdk_display_get_default()) != 0   # transparent window parts need a compositor
  lastH = int(H0 * sf.float + 0.5)
  lastY = baseY
  if fullWin:
    lastH = 0   # the first layout resizes the window to its full height
    applyLayout()
  else:
    x11Move(window, baseX, baseY)
  x11SetAbove(window, st.isPinnedTop)

proc onTimer(id: int) =
  case id
  of TIMER_THEME: applyTheme()
  of TIMER_PLACE: placeWindow()
  of TIMER_ANIM: onAnimTick()
  of TIMER_ROTATE:
    if not st.isHovered: nextHeadline()
  of TIMER_RESUME:
    killTimer(TIMER_RESUME)
    if not st.isHovered: startRotation()
  of TIMER_REFRESH:
    saveSeenIfDirty()
    if linkBuiltinActive(): startFetch()   # in daemon mode the daemon fetches
  else: discard

proc onUi(m: UiMsg) =
  case m
  of umFetched: applyFetched()
  of umFeedLink: onFeedLink()

proc buildMenu() =
  menu = gtk_popover_new()
  gtk_widget_add_css_class(menu, "glance")
  gtk_popover_set_has_arrow(menu, FalseC)
  let box = gtk_box_new(GtkOrientationVertical, 0)
  const labels = ["Pin on top", "Next headline", "Open article", "Refresh now", "Settings…", "Quit"]
  for m in Menu:
    let b = gtk_button_new_with_label(labels[ord m].cstring)
    gtk_widget_add_css_class(b, "flat")
    connect(b, "clicked", menuClicked, cast[pointer](ord m))
    gtk_box_append(box, b)
    if m == mnPin: pinBtn = b
  statusLbl = gtk_label_new("")
  gtk_widget_add_css_class(statusLbl, "dim-label")
  gtk_box_append(box, statusLbl)
  gtk_popover_set_child(menu, box)
  gtk_widget_set_parent(menu, area)

proc main() =
  g_set_prgname(AppId)
  g_set_application_name("GlanceNews")
  # Cairo does all drawing: the built-in Adwaita theme and the software renderer are enough (and keep the
  # window transparency simple). An explicit setting of the user wins.
  if getEnv("GTK_THEME").len == 0: putEnv("GTK_THEME", "Adwaita")
  if getEnv("GSK_RENDERER").len == 0: putEnv("GSK_RENDERER", "cairo")
  if getEnv("GDK_DISABLE").len == 0: putEnv("GDK_DISABLE", "gl")
  gtk_init()
  applyTheme(force = true)
  own.statePath = appDir() / "feedstate.json"
  timerHandler = onTimer
  uiHandler = onUi
  cfg = loadSettings()
  st.rotationIntervalSec = cfg.rotateSec
  seen = loadSeen(nowUnix())
  feedList = loadFeeds()
  st.isPinnedTop = loadState().pinned

  let css = gtk_css_provider_new()
  gtk_css_provider_load_from_string(css, CssText)
  gtk_style_context_add_provider_for_display(gdk_display_get_default(), css, GtkStyleProviderPriorityApplication)

  window = gtk_window_new()
  gtk_window_set_title(window, "GlanceNews")
  gtk_window_set_icon_name(window, AppId)
  gtk_window_set_decorated(window, FalseC)
  # resizable: under X11 the program resizes the window itself; a fixed-size hint would make the window manager refuse
  gtk_window_set_resizable(window, TrueC)
  gtk_widget_add_css_class(window, "glance")
  area = gtk_drawing_area_new()
  gtk_widget_set_size_request(area, WinW.cint, H0.cint)
  gtk_drawing_area_set_draw_func(area, cast[pointer](drawCallback), nil, nil)
  gtk_window_set_child(window, area)

  let mouse = gtk_event_controller_motion_new()
  connect(mouse, "motion", motionCb)
  connect(mouse, "enter", enterCb)
  connect(mouse, "leave", leaveCb)
  gtk_widget_add_controller(area, mouse)
  let click = gtk_gesture_click_new()
  gtk_gesture_single_set_button(click, 0)
  connect(click, "pressed", pressedCb)
  connect(click, "released", releasedCb)
  gtk_widget_add_controller(area, click)
  connect(window, "close-request", closeRequested)
  buildMenu()

  curItem = placeholder()
  gtk_window_present(window)
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(linkConfig())
  startRotation()
  setTimer(TIMER_PLACE, 100)
  setTimer(TIMER_THEME, 2000)
  setTimer(TIMER_REFRESH, cfg.refreshMin * 60_000)
  while not quit:
    discard g_main_context_iteration(nil, TrueC)

main()
