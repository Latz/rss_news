## GlanceNews - ambient single-headline RSS widget (Linux / Wayland, Qt 6 through nimqt).
## A frameless, translucent window with KWin's blur behind the rounded content: the Windows version's acrylic glass.
## The headline logic (cluster, selection, animation timing, layout) is shared with Windows and the GTK version
## (../../common); what Wayland gives a client no other way is done through KWin and the session bus
## (common/Linux/qtwayland):
## - the place: KWin puts the widget where it was (placement script before the window maps) and reports it after every
##   drag together with the work area, which also tells whether the widget must expand upwards;
## - "Pin on top" (keepAbove) and the tool-window behaviour of the Windows version (not in the task manager, the window
##   switcher or the pager);
## - the light / dark choice of the desktop, live from xdg-desktop-portal (the GTK version polls every 2 s);
## - one instance on the session bus (de.latz.glancenews): a second start brings the widget forward.
## The window keeps one tall geometry (room to expand down or up); only the content is drawn at an offset, input and
## blur follow the content's shape.
from std/hashes import hash
import std/[strutils, monotimes, times, tables, os, options]
from std/posix import exitnow
import nimqt
import nimqt/[qwidget, qevent, qobject, qapplication, qguiapplication, qicon]
import dbus, desktop, kwinbridge, qtwidgets
import feedlink, feedbackend, feedremote
import types, anim, selection, feeds, config, daemonfeed, theme, layout, settings, settingsdlg, impressions

nimqt.init

const
  glue = currentSourcePath().parentDir / "ambglue.h"
  AppId = "de.latz.glancenews"
  Radius = 8.0
  TallH = 2 * H1 - H0           ## the window's fixed height: the header slot with room to expand down or up
  Rise = H1 - H0                ## the header slot's distance from the window top
  Margin = 24                   ## first start: this far from the top-right corner of the work area
  ToolWindowDelayMs = 400       # KWin knows the window only once it is mapped
  PlacementDoneMs = 2000
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue) & staticRead(glue.parentDir.parentDir.parentDir.parentDir / "common/Linux/qtwayland/src/qtkit.h")) & " */".}   # a changed header changes this file: Nim recompiles it

{.push header: glue.}
proc ambBegin(widget: pointer) {.importcpp: "amb::begin((QWidget*)#)".}
proc ambEnd() {.importcpp: "amb::end()".}
proc ambFillRounded(l, t, r, b, radius, cr, cg, cb, ca: cdouble) {.importcpp: "amb::fillRounded(@)".}
proc ambStrokeRounded(l, t, r, b, radius, cr, cg, cb, ca: cdouble) {.importcpp: "amb::strokeRounded(@)".}
proc ambFillRect(l, t, r, b, cr, cg, cb, ca: cdouble) {.importcpp: "amb::fillRect(@)".}
proc ambSave() {.importcpp: "amb::save()".}
proc ambRestore() {.importcpp: "amb::restore()".}
proc ambTranslate(dx, dy: cdouble) {.importcpp: "amb::translate(@)".}
proc ambClipRect(x, y, w, h: cdouble) {.importcpp: "amb::clipRect(@)".}
proc ambClipRounded(l, t, r, b, radius: cdouble) {.importcpp: "amb::clipRounded(@)".}
proc ambTextWidth(text: cstring, len: cint, px: cdouble, bold: bool): cdouble {.importcpp: "amb::textWidth(@)".}
proc ambDrawText(text: cstring, len: cint, px: cdouble, bold: bool, x, y, w, h, cr, cg, cb, ca: cdouble,
                 vcenter, center: bool, lines: cint) {.importcpp: "amb::drawText(@)".}
proc ambSetShape(widget: pointer, x, y, w, h, radius: cdouble) {.importcpp: "amb::setShape((QWidget*)#, @)".}
proc qkInitEvents(handler: proc (n: cint) {.cdecl.}) {.importcpp: "qk::initEvents(@)".}
proc qkPostEvent(n: cint) {.importcpp: "qk::postEvent(@)".}
proc qkWatchFd(fd: cint, onReady: proc () {.cdecl.}) {.importcpp: "qk::watchFd(@)".}
proc qkQtPrefersDark(): bool {.importcpp: "qk::qtPrefersDark()".}
proc qkStartMove(widget: pointer) {.importcpp: "qk::startMove((QWidget*)#)".}
proc qkRequestActivate(widget: pointer) {.importcpp: "qk::requestActivate((QWidget*)#)".}
proc qkMenuBegin(parent: pointer) {.importcpp: "qk::menuBegin((QWidget*)#)".}
proc qkMenuAdd(label: cstring, checked: bool, action: cint) {.importcpp: "qk::menuAdd(@)".}
proc qkMenuSeparator() {.importcpp: "qk::menuSeparator()".}
proc qkMenuPopup(parent: pointer, x, y: cfloat) {.importcpp: "qk::menuPopup((QWidget*)#, #, #)".}
proc qkSaveGrab(widget: pointer, path: cstring) {.importcpp: "qk::saveGrab((QWidget*)#, #)".}
{.pop.}

proc mouseX(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().x()".}
proc mouseY(e: ptr QMouseEvent): cdouble {.importcpp: "#->position().y()".}
proc mouseButton(e: ptr QMouseEvent): cint {.importcpp: "(int)#->button()".}
proc timerIdOf(e: ptr QTimerEvent): cint {.importcpp: "#->timerId()".}
proc setCursorShape(widget: pointer, shape: cint) {.importcpp: "((QWidget*)#)->setCursor(QCursor((Qt::CursorShape)#))", header: "<QCursor>".}
proc widgetUpdate(widget: pointer) {.importcpp: "((QWidget*)#)->update()", header: "<QWidget>".}
proc widgetStartTimer(widget: pointer, ms: cint): cint {.importcpp: "((QObject*)#)->startTimer(#)", header: "<QObject>".}
proc widgetKillTimer(widget: pointer, id: cint) {.importcpp: "((QObject*)#)->killTimer(#)", header: "<QObject>".}
proc quitApplication() {.importcpp: "QCoreApplication::quit()", header: "<QCoreApplication>".}
proc openUrlQt(url: cstring): bool {.importcpp: "QDesktopServices::openUrl(QUrl(QString::fromUtf8(#)))", header: "<QDesktopServices>".}
proc malloc_trim(pad: csize_t): cint {.importc, header: "<malloc.h>".}

const
  LeftButton = 1
  RightButton = 2
  ArrowCursor = 0
  PointingHandCursor = 13

type
  UiMsg = enum umFetched, umFeedLink
  TimerKind = enum tkAnim, tkRotate, tkResume, tkRefresh, tkToolWindow, tkPlacementDone, tkScreenshot

var
  cfg = DefaultSettings            ## settings of glancenews.conf
  seen: SeenStore                  ## shown headlines, kept across restarts (glancenews.seen)
  seenDirty = false
  pal = DarkPalette                ## colours of the theme in use (see applyTheme)
  widgetHandle: pointer            ## the widget (QWidget*)
  st = WidgetState(isPinnedTop: true, rotationIntervalSec: 30, currentIndex: -1)
  prevItem, curItem: HeadlineItem
  morphStart: int64
  morphing = false
  expandP = 0.0
  expandDir = 0
  lastTick: int64
  btnHot = false
  baseX, baseY = 0                 ## top-left of the collapsed widget (desktop coordinates, from KWin)
  placeKnown = false               ## baseX / baseY are real (KWin answered or put the widget there)
  flipUp = false                   ## near the bottom of the work area the widget expands upwards
  shapeH = -1.0                    ## height of the shape (input, blur) last set
  shapeFlip = false
  pressed = false
  dragMoved = false
  pressX, pressY = 0.0
  feedList: seq[FeedSource]
  own: OwnFetch                    ## own fetching: feedcore fetcher state (feedstate.json in the app dir)
  fetching = false
  daemonItems: seq[HeadlineItem]   ## everything the daemon delivered so far (merged and aged by mergeClusters)
  feedStatus = ""                  ## which way fetches, from the feedlink thread
  timers: array[TimerKind, cint]
  kwin = false
  placing = false
  closing = false
  askingKwin = false
  geometryAnswers = 0
  systemLook: Appearance
  application: ptr QApplication
  area: WindowGeometry             ## KWin's last answer with the work area (areaKnown = false before the first)

let startTime = getMonoTime()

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

proc accentColor(p: PriorityLevel): Color =
  case p
  of plBreaking: (1.0, 0.40, 0.15, 1.0)
  of plHigh: (0.25, 0.55, 1.0, 1.0)
  else: (0.60, 0.60, 0.64, 1.0)

proc heightDip(): float = heightAt(expandP)
proc winOff(): float = contentTop(flipUp, heightDip())   ## where the content starts inside the tall window
proc popOff(): float = popoverOffset(flipUp)
proc btnRect(): Box = buttonBox(flipUp)

proc invalidate() =
  if widgetHandle != nil: widgetUpdate(widgetHandle)

proc startTimer(kind: TimerKind, ms: int) =
  if widgetHandle == nil: return
  if timers[kind] != 0: widgetKillTimer(widgetHandle, timers[kind])
  timers[kind] = widgetStartTimer(widgetHandle, cint(max(1, ms)))

proc stopTimer(kind: TimerKind) =
  if widgetHandle != nil and timers[kind] != 0: widgetKillTimer(widgetHandle, timers[kind])
  timers[kind] = 0

proc openUrl(u: string) =
  if u.startsWith("http://") or u.startsWith("https://"): discard openUrlQt(u.cstring)

# ------------------------------------------------------------------ the place (KWin)

proc saveWindowState() =
  saveState(SavedState(x: baseX, y: baseY, pinned: st.isPinnedTop, valid: placeKnown))

proc handleBus()

proc takeGeometry(geometry: WindowGeometry) =
  ## KWin's report: the tall window's frame, and the work area it is on.
  if geometry.areaKnown: area = geometry
  baseX = geometry.x
  baseY = baseFromTall(geometry.y, 1)
  placeKnown = true
  if geometry.areaKnown:
    let wasFlipped = flipUp
    flipUp = flipsUp(baseY, H1, H0, geometry.areaY, geometry.areaY + geometry.areaHeight)
    if flipUp != wasFlipped: invalidate()

proc refreshPlace() =
  ## Asks KWin where the widget is (and the work area) and waits for the answer (at most a second).
  if not kwin or askingKwin or not requestGeometry(withArea = true): return
  askingKwin = true
  let before = geometryAnswers
  busWaitFor(1000, proc (): bool =
    handleBus()
    geometryAnswers != before)
  askingKwin = false

proc moveTo(x, y: int) =
  ## Puts the collapsed widget's top-left at (x, y) (the window itself starts Rise above).
  if not kwin: return
  installPlacementWatcher(x, y - Rise)   # also moves the mapped window (the script runs over the existing ones)
  unloadScript(placementPlugin())
  (baseX, baseY, placeKnown) = (x, y, true)

proc setPinned(on: bool) =
  st.isPinnedTop = on
  if kwin: setKeepAbove(on)

# ------------------------------------------------------------------ rendering

proc fillRounded(l, t, r, b, rad: float, c: Color, alpha = 1.0) = ambFillRounded(l, t, r, b, rad, c.r, c.g, c.b, c.a * alpha)
proc strokeRounded(l, t, r, b, rad: float, c: Color) = ambStrokeRounded(l, t, r, b, rad, c.r, c.g, c.b, c.a)
proc fillRect(l, t, r, b: float, c: Color) = ambFillRect(l, t, r, b, c.r, c.g, c.b, c.a)

proc drawText(s: string, px: float, bold: bool, x, y, w, h: float, c: Color, alpha: float,
              vcenter = false, center = false, lines = 0) =
  if s.len == 0: return
  ambDrawText(s.cstring, cint(s.len), px, bold, x, y, w, h, c.r, c.g, c.b, c.a * alpha, vcenter, center, cint(lines))

proc textWidth(s: string, px: float, bold: bool): float = ambTextWidth(s.cstring, cint(s.len), px, bold)

proc drawHeader(it: HeadlineItem, dy, alpha: float) =
  if alpha <= 0.001: return
  drawText(it.title, 14, true, 16, 7 + dy, WinW - 28, 40, pal.ink, alpha, lines = 2)
  drawText(metaOf(it), 10.5, false, 16, 49 + dy, WinW - 28, 16, pal.meta, alpha, lines = 1)

proc paint() =
  let h = heightDip()
  const white: Color = (1.0, 1.0, 1.0, 1.0)
  ambTranslate(0, winOff())
  fillRounded(0, 0, WinW, h, Radius, (pal.tint.r, pal.tint.g, pal.tint.b, 0.80))   # KWin blurs the desktop behind it
  ambSave()
  ambClipRounded(0, 0, WinW, h, Radius)
  fillRect(Radius, 1, WinW - Radius, 2, pal.specular)

  let shown = if st.currentIndex in 0 ..< st.headlines.len: curItem else: placeholder()
  fillRect(0, 10, 3, h - 10, accentColor(shown.priority))

  # header with morph
  let hy = headerOffset(flipUp, h)
  ambSave()
  ambClipRect(4, hy, WinW - 4, H0)
  if morphing:
    let t = clamp01(float32(tick() - morphStart) / float32(MorphMs))
    let e = easeOutCubic(t).float
    drawHeader(prevItem, hy - SlidePx.float * e, 1 - e)
    drawHeader(shown, hy + SlidePx.float * (1 - e), e)
  else:
    drawHeader(shown, hy, 1)
  ambRestore()

  # popover content
  if expandP > 0.02:
    let a = clamp01(float32((expandP - 0.1) / 0.9)).float
    ambSave()
    let o = popOff()
    ambClipRect(4, H0 - 2 + o, WinW - 4, h - H0 + 2)
    fillRounded(10, 66 + o, WinW - 10, 118 + o, 10, pal.glass)
    strokeRounded(10.5, 66.5 + o, WinW - 10.5, 117.5 + o, 10, pal.rim)
    drawText(shown.summary, 11.5, false, 18, 71 + o, WinW - 36, 44, pal.summary, a)
    var x = 16.0
    let b = btnRect()
    for i, p in shown.publishers:
      if i >= 3: break
      let w = textWidth(p, 10, false) + 18
      if x + w > b.left - 6: break
      fillRounded(x, 124 + o, x + w, 144 + o, 10, pal.glass)
      strokeRounded(x + 0.5, 124.5 + o, x + w - 0.5, 143.5 + o, 10, pal.rim)
      drawText(p, 10, false, x, 124 + o, w, 20, pal.pillText, a, vcenter = true, center = true, lines = 1)
      x += w + 6
    fillRounded(b.left, b.top, b.right, b.bottom, 12, accentColor(plHigh), a * (if btnHot: 1.0 else: 0.82))
    drawText("Read More", 10.5, true, b.left, b.top, b.right - b.left, b.bottom - b.top, white, a,
             vcenter = true, center = true, lines = 1)
    ambRestore()
  ambRestore()
  strokeRounded(0.5, 0.5, WinW - 0.5, h - 0.5, Radius, pal.rim)

proc updateShape() =
  ## Input and blur only where the content is (the rest of the tall window is transparent and lets the pointer through).
  let h = heightDip()
  if abs(h - shapeH) < 0.5 and flipUp == shapeFlip: return
  shapeH = h
  shapeFlip = flipUp
  ambSetShape(widgetHandle, 0, winOff(), WinW, h, Radius)

proc applyLayout() =
  updateShape()
  invalidate()

proc ensureAnim() =
  applyLayout()
  if timers[tkAnim] == 0:
    lastTick = tick()
    startTimer(tkAnim, 16)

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
    stopTimer(tkAnim)
    when defined(hoverDebug): stderr.writeLine("anim end expandP=", expandP, " hovered=", st.isHovered)

# ------------------------------------------------------------------ headline logic (as in the GTK version)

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

proc startRotation() = startTimer(tkRotate, st.rotationIntervalSec * 1000)

proc notifyFetched(context: int) {.nimcall, gcsafe.} =
  ## Runs on the fetch thread: only wakes the UI thread.
  discard context
  qkPostEvent(cint(ord(umFetched) + 1))

proc uiNotify(target: int, msg: uint32) {.nimcall, gcsafe.} =
  discard target
  qkPostEvent(cint(msg) + 1)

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
      invalidate()
  else:
    invalidate()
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

# ------------------------------------------------------------------ theme, settings

proc applyTheme(force = false) =
  ## The desktop's light / dark choice from the portal (live), or the one set in the settings.
  let dark = case cfg.theme
             of tmSystem: systemLook.prefersDark(qkQtPrefersDark())
             of tmDark: true
             of tmLight: false
  if not force and dark == pal.dark: return
  pal = paletteFor(dark)
  invalidate()

proc linkConfig(): LinkConfig =
  ## feedDaemon=never wins; an address in the settings means the external daemon, else the local one when it runs.
  let setting = if feedDaemonNever(): dsNever elif cfg.daemonUrl.len > 0: dsRemote else: dsAuto
  LinkConfig(maxIntervalMinutes: 1440, appId: DaemonAppId, workDir: appDir(), intervalMinutes: cfg.refreshMin, maxAgeDays: 0,
             setting: setting, feeds: toEntries(feedList),
             remoteUrl: cfg.daemonUrl, remoteToken: cfg.daemonToken, remoteInsecure: cfg.daemonInsecure,
             remoteCall: remoteCall,
             hwnd: 0, msg: uint32(ord(umFeedLink)), notify: uiNotify)

proc settingsSaved(s: Settings, feedsText: string, never: bool) =
  let newList = parseFeedLines(feedsText)
  let listChanged = newList != feedList
  let relink = listChanged or never != feedDaemonNever() or s.refreshMin != cfg.refreshMin or
               s.daemonUrl != cfg.daemonUrl or s.daemonToken != cfg.daemonToken or s.daemonInsecure != cfg.daemonInsecure
  cfg = s
  saveSettings(s)
  st.rotationIntervalSec = s.rotateSec
  if not st.isHovered: startRotation()
  startTimer(tkRefresh, s.refreshMin * 60_000)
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
      invalidate()
  if listChanged or never != feedDaemonNever(): saveFeeds(feedList, never)
  if relink:
    restartLink(linkConfig())
    if listChanged: linkSetFeeds(toEntries(feedList))

proc showSettings() =
  var text = ""
  for f in feedList: text.add f.name & " | " & f.url & "\n"
  openSettings(widgetHandle, cfg, text, feedDaemonNever(), settingsSaved)

proc quitWidget() =
  if widgetHandle != nil: discard cast[ptr QWidget](widgetHandle).close()

proc showMenu(x, y: float) =
  qkMenuBegin(widgetHandle)
  qkMenuAdd("Pin on top", st.isPinnedTop, registerAction(proc () =
    setPinned(not st.isPinnedTop)
    saveWindowState()))
  qkMenuAdd("Next headline", false, registerAction(nextHeadline))
  qkMenuAdd("Open article", false, registerAction(proc () =
    if st.currentIndex in 0 ..< st.headlines.len: openUrl(st.headlines[st.currentIndex].url)))
  qkMenuAdd("Refresh now", false, registerAction(proc () =
    if linkBuiltinActive(): startFetch(manual = true) else: linkRefresh()))
  qkMenuAdd("Settings…", false, registerAction(showSettings))
  qkMenuSeparator()
  if feedStatus.len > 0: qkMenuAdd(feedStatus.cstring, false, registerAction(proc () = discard))
  qkMenuAdd("Quit", false, registerAction(quitWidget))
  qkMenuPopup(widgetHandle, x, y)

# ------------------------------------------------------------------ D-Bus

proc handleBus() =
  busProcess()
  for incoming in busTake():
    if incoming.signal:
      if systemLook.appearanceChanged(incoming): applyTheme()
    elif incoming.iface == appId:
      case incoming.member
      of "Activate":   # a second start: the widget comes forward
        let activation = parseActivation(incoming.strings)
        if activation.token.len > 0: putEnv("XDG_ACTIVATION_TOKEN", activation.token)
        qkRequestActivate(widgetHandle)
        if activation.token.len == 0 and kwin: activateWindow()
      of "Geometry":   # KWin: after a drag (watcher) or on request; with the work area
        if incoming.strings.len > 0:
          let answer = parseGeometry(incoming.strings[0])
          if answer.isSome:
            takeGeometry(answer.get)
            inc geometryAnswers
            if not askingKwin and not closing: saveWindowState()
      else: discard

proc onBusReady() {.cdecl.} = handleBus()

proc onUiEvent(n: cint) {.cdecl.} =
  case n - 1
  of ord(umFetched): applyFetched()
  of ord(umFeedLink): onFeedLink()
  else: discard

# ------------------------------------------------------------------ the window

proc contentY(y: float): float = y - winOff()   ## window -> content coordinates

proc insideContent(x, wy: float): bool =
  ## The point (window coordinates) is on the drawn widget, not on the transparent rest of the tall window.
  let y = contentY(wy)
  x >= 0 and x < WinW.float and y >= 0 and y < heightDip()

proc onLeave() =
  if not st.isHovered: return
  st.isHovered = false
  btnHot = false
  pressed = false
  setCursorShape(widgetHandle, ArrowCursor)
  expandDir = -1
  startTimer(tkResume, 2000)
  ensureAnim()

proc onHover(x, wy: float) =
  let y = contentY(wy)
  if not st.isHovered:
    st.isHovered = true
    stopTimer(tkRotate)
    stopTimer(tkResume)
    expandDir = 1
    ensureAnim()
  let b = btnRect()
  let hot = expandP > 0.5 and x >= b.left and x <= b.right and y >= b.top and y <= b.bottom
  if hot != btnHot:
    btnHot = hot
    setCursorShape(widgetHandle, cint(if hot: PointingHandCursor else: ArrowCursor))
    invalidate()
  if pressed and not dragMoved and (abs(x - pressX) > 3 or abs(wy - pressY) > 3):
    dragMoved = true
    pressed = false
    qkStartMove(widgetHandle)   # KWin moves it; the geometry watcher reports the new place

proc firstPlacement() =
  ## Once the window is mapped: KWin's word on the place and the work area. A widget that was never placed, or that
  ## would now be outside the work area (another screen setup), goes to the top-right corner.
  refreshPlace()
  if not kwin or not area.areaKnown: return
  let inside = baseX >= area.areaX and baseX < area.areaX + area.areaWidth - 40 and
               baseY >= area.areaY and baseY < area.areaY + area.areaHeight - 40
  if loadState().valid and inside: return
  moveTo(area.areaX + area.areaWidth - WinW - Margin, area.areaY + Margin)
  flipUp = flipsUp(baseY, H1, H0, area.areaY, area.areaY + area.areaHeight)
  saveWindowState()
  applyLayout()

inheritQObject(GlanceWidget, QWidget):
  override paintEvent(e: ptr QPaintEvent):
    ambBegin(cast[pointer](this))
    paint()
    ambEnd()

  override mousePressEvent(e: ptr QMouseEvent):
    case mouseButton(e)
    of LeftButton:
      pressed = true
      dragMoved = false
      pressX = mouseX(e)
      pressY = mouseY(e)
    of RightButton: showMenu(mouseX(e), mouseY(e))
    else: discard

  override mouseReleaseEvent(e: ptr QMouseEvent):
    if mouseButton(e) == LeftButton and pressed:
      pressed = false
      if st.currentIndex in 0 ..< st.headlines.len: openUrl(st.headlines[st.currentIndex].url)

  override mouseMoveEvent(e: ptr QMouseEvent):
    when defined(hoverDebug): stderr.writeLine("move ", mouseX(e), " ", mouseY(e), " hovered=", st.isHovered)
    # the input mask should keep the pointer on the content; where a compositor or Qt delivers moves over the
    # transparent rest of the window anyway (no leave then), such a move counts as leaving
    if insideContent(mouseX(e), mouseY(e)) or (pressed and not dragMoved): onHover(mouseX(e), mouseY(e))
    else: onLeave()

  override enterEvent(e: ptr QEnterEvent):
    discard   # the first move does the rest (it knows where the pointer is)

  override leaveEvent(e: ptr QEvent):
    when defined(hoverDebug): stderr.writeLine("leave hovered=", st.isHovered)
    onLeave()

  override timerEvent(e: ptr QTimerEvent):
    let id = timerIdOf(e)
    for kind in TimerKind:
      if timers[kind] != id or id == 0: continue
      case kind
      of tkAnim: onAnimTick()
      of tkRotate:
        if not st.isHovered: nextHeadline()
      of tkResume:
        stopTimer(tkResume)
        if not st.isHovered: startRotation()
      of tkRefresh:
        saveSeenIfDirty()
        if linkBuiltinActive(): startFetch()   # in daemon mode the daemon fetches
      of tkToolWindow:
        stopTimer(tkToolWindow)
        if kwin: setToolWindow(st.isPinnedTop)   # no taskbar / switcher / pager entry, pinned as chosen
        firstPlacement()
      of tkPlacementDone:
        stopTimer(tkPlacementDone)
        unloadScript(placementPlugin())
        placing = false
      of tkScreenshot:   # tests: $GLANCENEWS_SCREENSHOT=<file.png> saves the window after a while and quits
        stopTimer(tkScreenshot)
        qkSaveGrab(cast[pointer](this), getEnv("GLANCENEWS_SCREENSHOT").cstring)
        quitWidget()
      break

  override closeEvent(e: ptr QCloseEvent):
    closing = true
    for kind in TimerKind: stopTimer(kind)
    refreshPlace()   # the last word on the place, also after moves no watcher saw
    stopLink()       # the thread only; the daemon keeps serving GlanceNews
    saveWindowState()
    saveSeenIfDirty()
    quitApplication()

proc main() =
  setAppId(AppId)
  if busOpen() and not becomeSingle():
    if handOver(commandLineParams()): quit(0)
  application = newQApplication(commandLineParams())
  static_QGuiApplication_setDesktopFileName(Q AppId)    # Wayland app id: KWin finds the widget by it
  static_QCoreApplication_setApplicationName(Q "glancenews")
  static_QGuiApplication_setApplicationDisplayName(Q "GlanceNews")
  static_QGuiApplication_setWindowIcon(static_QIcon_fromTheme(Q AppId))
  initWidgetKit()
  qkInitEvents(onUiEvent)
  if busReady():
    discard watchAppearance()
    systemLook = readAppearance()
    qkWatchFd(busFd().cint, onBusReady)
    kwin = kwinAvailable()

  own.statePath = appDir() / "feedstate.json"
  cfg = loadSettings()
  st.rotationIntervalSec = cfg.rotateSec
  seen = loadSeen(nowUnix())
  feedList = loadFeeds()
  let saved = loadState()
  st.isPinnedTop = saved.pinned
  applyTheme(force = true)

  let widget = newGlanceWidget()
  widgetHandle = cast[pointer](widget)
  widget.setWindowTitle(Q "GlanceNews")
  widget.setWindowFlag(FramelessWindowHint, true)
  widget.setWindowFlag(Tool, true)
  widget.setAttribute(WA_TranslucentBackground, true)
  widget.setMouseTracking(true)
  widget.setFixedSize(WinW.cint, TallH.cint)
  if kwin:
    if saved.valid:
      (baseX, baseY, placeKnown) = (saved.x, saved.y, true)
      placing = installPlacementWatcher(saved.x, saved.y - Rise)   # before show(): KWin places it as it maps it
    installGeometryWatcher(withArea = true)                       # KWin reports the place after every drag
  curItem = placeholder()
  widget.show()
  applyLayout()
  # which way fetches is decided on the feedlink thread; its first event (onFeedLink) starts the own fetching
  # when there is no daemon
  startLink(linkConfig())
  startRotation()
  startTimer(tkRefresh, cfg.refreshMin * 60_000)
  startTimer(tkToolWindow, ToolWindowDelayMs)
  if placing: startTimer(tkPlacementDone, PlacementDoneMs)
  if getEnv("GLANCENEWS_EXPAND") == "1": (expandP, st.isHovered) = (1.0, true)   # tests: the expanded widget
  if getEnv("GLANCENEWS_SCREENSHOT").len > 0: startTimer(tkScreenshot, parseInt(getEnv("GLANCENEWS_SCREENSHOT_MS", "4000")))
  discard application.exec()
  if kwin:
    unloadScript(watcherPlugin())
    if placing: unloadScript(placementPlugin())
  busClose()
  exitnow(0)   # the fetch threads may still wait for jobs: no C++ teardown under them

nimqt.insertAllSlotImplementations

when isMainModule:
  main()
