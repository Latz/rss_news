## Minimale UI in Direct2D/DirectWrite: halbtransparente, einklappbare Panels,
## Buttons, Texteingabefeld, Toolbar mit Suchfeld.
##
## Immediate-Mode: Jede Zeichenfunktion registriert ihre klickbaren Rechtecke
## (`hot`); im naechsten Frame wertet `hit` Klicks gegen die Liste des
## vorherigen Frames aus (die zuletzt gezeichnete Position ist die sichtbare).
## Textlayouts werden gecacht statt pro Frame neu erstellt.
import std/[strformat, strutils, tables, unicode]
import ../[eventlog, poller, textfield, textutil]
when defined(windows): import ../win32/[com, d2d, dwrite, window]
else: import qt/[com, d2d, dwrite, window]   # Wayland: ../../Wayland/src/qt (QPainter)

type
  UiFont* = enum
    ufBody, ufSmall, ufTitle

  ActionKind* = enum
    akNone, akToolFeeds, akToolSettings, akFocusSearch, akClearSearch,
    akFocusFeedUrl, akFocusDaemonUrl, akFocusDaemonToken, akApplyDaemon, akRequestAccess, akAddFeed, akFeedToggle, akFeedDelete, akSetting,
    akStorySelect, akStoryOpen, akClosePanel, akCollapse, akOpenDebug

  Action* = object
    kind*: ActionKind
    arg*, arg2*: int

  PanelKind* = enum
    pkNone, pkFeeds, pkSettings, pkStory, pkDebug

  Focus* = enum
    fcNone, fcSearch, fcFeedUrl, fcDaemonUrl, fcDaemonToken

  StoryItem* = object
    ## Ein Artikel in der Story-Timeline.
    id*: int64
    stamp*, source*, title*, summary*, link*: string
    isFirst*, isLast*: bool
    rot*: float32

  SettingsView* = object
    threshold*: float
    windowHours*, rotDays*, intervalMin*: int
    daemonMode*: int         ## 0 automatisch (lokal), 1 extern (HTTP), 2 aus
    daemonInsecure*: bool    ## Zertifikatsfehler des externen Daemons ignorieren
    daemonSource*: string    ## aktive Quelle laut feeddaemon-Link (Statuszeile)
    pairStatus*: string      ## Stand von "Zugang anfragen" ("" = nichts angefragt)

  Cached = tuple[layout: Com, w, h: float32]

  Ui* = ref object
    gfx: Gfx
    dw: DWrite
    fonts: array[UiFont, Com]
    cache: Table[string, Cached]
    hot, prevHot: seq[tuple[r: RectF, a: Action]]
    areas, prevAreas: seq[RectF]
    mx, my, time: float32
    panel*: PanelKind
    collapsed*: bool
    focus*: Focus
    search*, feedUrl*, daemonUrl*, daemonToken*: TextField
    scroll*: array[PanelKind, float32]
    contentH: array[PanelKind, float32]
    bodyClip: RectF   # sichtbarer Bereich des scrollbaren Panel-Inhalts
    inBody: bool

const
  PanelWidth* = 440.0'f32
  HeaderH = 34.0'f32
  TextMain = rgba(0.88, 0.84, 0.72)
  TextMuted = rgba(0.62, 0.58, 0.48)
  TextAccent = rgba(0.98, 0.90, 0.66)
  TextDanger = rgba(0.92, 0.56, 0.50)
  PanelBg = rgba(0.045, 0.055, 0.035, 0.74)   # Glas: Hintergrund scheint durch
  Border = rgba(0.80, 0.72, 0.56, 0.35)
  ButtonBg = rgba(0.80, 0.72, 0.56, 0.14)
  ButtonHover = rgba(0.80, 0.72, 0.56, 0.30)
  MaxCachedLayouts = 500

proc newUi*(gfx: Gfx, dwrite: DWrite): Ui =
  ## Erzeugt die UI samt Schriftformaten (Segoe UI).
  result = Ui(gfx: gfx, dw: dwrite)
  result.fonts[ufBody] = dwrite.textFormat("Segoe UI", 14)
  result.fonts[ufSmall] = dwrite.textFormat("Segoe UI", 12)
  result.fonts[ufTitle] = dwrite.textFormat("Segoe UI", 16, WeightSemiBold)

proc clearCache(ui: Ui) =
  for _, cached in ui.cache.mpairs:
    var layout = cached.layout
    comRelease(layout)
  ui.cache.clear()

proc destroy*(ui: Ui) =
  ## Gibt Layouts und Formate frei.
  ui.clearCache()
  for font in UiFont:
    comRelease(ui.fonts[font])

proc beginFrame*(ui: Ui, mx, my, time: float32) =
  ## Beginnt einen UI-Frame (Mausposition in DIPs, Animationszeit).
  ui.prevHot = ui.hot
  ui.prevAreas = ui.areas
  ui.hot.setLen(0)
  ui.areas.setLen(0)
  ui.mx = mx
  ui.my = my
  ui.time = time
  if ui.cache.len > MaxCachedLayouts: ui.clearCache()

func contains(rect: RectF, x, y: float32): bool =
  x >= rect.left and x <= rect.right and y >= rect.top and y <= rect.bottom

proc hit*(ui: Ui, x, y: float32): Action =
  ## Oberste Aktion unter (x, y) laut letztem Frame (akNone, wenn keine).
  for i in countdown(ui.prevHot.high, 0):
    if ui.prevHot[i].r.contains(x, y): return ui.prevHot[i].a
  Action(kind: akNone)

proc overUi*(ui: Ui, x, y: float32): bool =
  ## Liegt (x, y) ueber einem Panel oder der Toolbar?
  for rect in ui.prevAreas:
    if rect.contains(x, y): return true

proc scrollBy*(ui: Ui, notches: float32) =
  ## Scrollt das offene Panel (Mausrad ueber dem Panel).
  ui.scroll[ui.panel] -= notches * 48

# --- Text -------------------------------------------------------------------

proc layoutFor(ui: Ui, text: string, font: UiFont, width: float32): Cached =
  let key = $font.ord & "|" & $width.int & "|" & text
  if key in ui.cache: return ui.cache[key]
  let layout = ui.dw.textLayout(text, ui.fonts[font], max(width, 1), 4000)
  let (w, h) = measure(layout)
  result = (layout: layout, w: w, h: h)
  ui.cache[key] = result

proc textWidth*(ui: Ui, text: string, font: UiFont): float32 =
  ## Breite eines einzeiligen Textes in DIPs.
  if text.len == 0: return 0
  ui.layoutFor(text, font, 4000).w

proc drawText(ui: Ui, x, y, width: float32, text: string, font: UiFont,
    color: ColorF): float32 =
  ## Zeichnet umbrechenden Text; liefert die Hoehe.
  if text.len == 0: return 0
  let layout = ui.layoutFor(text, font, width)
  ui.gfx.setColor(color)
  ui.gfx.drawLayout(x, y, layout.layout)
  layout.h

# --- Widgets ----------------------------------------------------------------

proc register(ui: Ui, rect: RectF, action: Action) =
  ## Merkt ein klickbares Rechteck; im scrollbaren Bereich nur den sichtbaren Teil.
  var rounded = rect
  if ui.inBody:
    rounded.left = max(rounded.left, ui.bodyClip.left)
    rounded.right = min(rounded.right, ui.bodyClip.right)
    rounded.top = max(rounded.top, ui.bodyClip.top)
    rounded.bottom = min(rounded.bottom, ui.bodyClip.bottom)
    if rounded.left >= rounded.right or rounded.top >= rounded.bottom: return
  ui.hot.add (r: rounded, a: action)

proc button(ui: Ui, rect: RectF, label: string, action: Action, font = ufBody,
    color = TextMain) =
  let hover = rect.contains(ui.mx, ui.my)
  ui.gfx.setColor(if hover: ButtonHover else: ButtonBg)
  ui.gfx.fillRect(rect)
  let w = ui.textWidth(label, font)
  let h = ui.layoutFor(label, font, 4000).h
  discard ui.drawText(rect.left + (rect.right - rect.left - w) / 2, rect.top + (rect.bottom - rect.top - h) / 2,
    rect.right - rect.left, label, font, color)
  ui.register(rect, action)

proc textInput(ui: Ui, rect: RectF, field: TextField, focused: bool,
    placeholder: string, focusAction: Action, mask = false) =
  ui.gfx.setColor(rgba(0, 0, 0, 0.35))
  ui.gfx.fillRect(rect)
  ui.gfx.setColor(if focused: rgba(0.98, 0.90, 0.66, 0.8) else: Border)
  ui.gfx.strokeRect(rect, if focused: 1.5 else: 1.0)
  ui.gfx.pushClip(RectF(left: rect.left + 4, top: rect.top, right: rect.right - 4, bottom: rect.bottom))
  let h = ui.layoutFor("Ag", ufBody, 4000).h
  let ty = rect.top + (rect.bottom - rect.top - h) / 2
  # horizontal scrollen, damit der Caret sichtbar bleibt
  let shown = if mask: "*".repeat(field.runeCount) else: field.text
  let caretX = ui.textWidth(if mask: "*".repeat(field.beforeCaret.runeLen) else: field.beforeCaret, ufBody)
  let avail = rect.right - rect.left - 30
  let shift = if caretX > avail: caretX - avail else: 0.0'f32
  if field.text.len == 0 and not focused:
    discard ui.drawText(rect.left + 8, ty, 2000, placeholder, ufBody, TextMuted)
  else:
    discard ui.drawText(rect.left + 8 - shift, ty, 4000, shown, ufBody, TextMain)
  if focused and (int(ui.time * 2) mod 2 == 0):
    ui.gfx.setColor(TextAccent)
    ui.gfx.fillRect(RectF(left: rect.left + 8 + caretX - shift, top: ty,
      right: rect.left + 9.5'f32 + caretX - shift, bottom: ty + h))
  ui.gfx.popClip()
  ui.register(rect, focusAction)
  ui.areas.add rect

# --- Toolbar ----------------------------------------------------------------

proc drawToolbar*(ui: Ui, viewW: float32, searchInfo: string) =
  ## Suchfeld und Panel-Schalter oben rechts.
  let right = viewW - 12
  let btnSettings = RectF(left: right - 112, top: TitleBarDip + 8, right: right, bottom: TitleBarDip + 38)
  let btnFeeds = RectF(left: btnSettings.left - 70, top: TitleBarDip + 8, right: btnSettings.left - 8, bottom: TitleBarDip + 38)
  let field = RectF(left: btnFeeds.left - 8 - 300, top: TitleBarDip + 8, right: btnFeeds.left - 8, bottom: TitleBarDip + 38)
  ui.textInput(field, ui.search, ui.focus == fcSearch, "Suche (S) ...",
    Action(kind: akFocusSearch))
  if ui.search.text.len > 0:
    ui.button(RectF(left: field.right - 26, top: TitleBarDip + 12, right: field.right - 4, bottom: TitleBarDip + 34),
      "x", Action(kind: akClearSearch), ufSmall)
  ui.button(btnFeeds, "Feeds", Action(kind: akToolFeeds))
  ui.button(btnSettings, "Einstellungen", Action(kind: akToolSettings))
  ui.areas.add btnFeeds
  ui.areas.add btnSettings
  if searchInfo.len > 0:
    discard ui.drawText(field.left + 2, 46, 300, searchInfo, ufSmall, TextMuted)

# --- Panels -----------------------------------------------------------------

proc panelRect*(viewW, viewH: float32, collapsed: bool): RectF =
  ## Rechteck des rechten Panels (eingeklappt: nur die Kopfzeile).
  RectF(left: viewW - 12 - PanelWidth, top: TitleBarDip + 54, right: viewW - 12,
    bottom: if collapsed: TitleBarDip + 54 + HeaderH else: viewH - 12)

proc beginPanel(ui: Ui, rect: RectF, title: string) =
  ui.gfx.setColor(PanelBg)
  ui.gfx.fillRect(rect)
  ui.gfx.setColor(Border)
  ui.gfx.strokeRect(rect)
  ui.gfx.setColor(rgba(1, 1, 1, 0.07))   # Glanzkante oben
  ui.gfx.fillRect(RectF(left: rect.left, top: rect.top, right: rect.right, bottom: rect.top + 34))
  ui.areas.add rect
  discard ui.drawText(rect.left + 12, rect.top + 7, rect.right - rect.left - 90, title, ufTitle, TextAccent)
  ui.button(RectF(left: rect.right - 56, top: rect.top + 5, right: rect.right - 32, bottom: rect.top + 29),
    (if ui.collapsed: "+" else: "-"), Action(kind: akCollapse), ufBody)
  ui.button(RectF(left: rect.right - 28, top: rect.top + 5, right: rect.right - 4, bottom: rect.top + 29),
    "x", Action(kind: akClosePanel), ufBody)

proc beginBody(ui: Ui, body: RectF) =
  ## Beginnt den scrollbaren Bereich (Zeichen-Clip und Klick-Begrenzung).
  ui.gfx.pushClip(body)
  ui.bodyClip = body
  ui.inBody = true

proc endBody(ui: Ui, body: RectF, contentH: float32) =
  ui.gfx.popClip()
  ui.inBody = false
  ui.contentH[ui.panel] = contentH
  let view = body.bottom - body.top
  if contentH > view:
    let track = view - 8
    let barH = max(track * view / contentH, 24)
    let maxScroll = contentH - view
    let barY = body.top + 4 + (track - barH) * (ui.scroll[ui.panel] / maxScroll)
    ui.gfx.setColor(rgba(0.80, 0.72, 0.56, 0.35))
    ui.gfx.fillRect(RectF(left: body.right - 5, top: barY, right: body.right - 2,
      bottom: barY + barH))

proc clampScroll(ui: Ui, body: RectF) =
  let maxScroll = max(ui.contentH[ui.panel] - (body.bottom - body.top), 0)
  ui.scroll[ui.panel] = clamp(ui.scroll[ui.panel], 0, maxScroll)

proc feedName(feed: FeedInfo): string =
  if feed.title.len > 0: feed.title else: hostOf(feed.url)

proc drawFeedsPanel*(ui: Ui, rect: RectF, feeds: seq[FeedInfo]) =
  ## Feed-Manager: Liste mit Aktiv-Schalter/Loeschen und Feld zum Hinzufuegen.
  ui.beginPanel(rect, "Feeds")
  if ui.collapsed: return
  const addH = 76.0'f32
  let body = RectF(left: rect.left + 1, top: rect.top + HeaderH, right: rect.right - 1,
    bottom: rect.bottom - addH)
  ui.clampScroll(body)
  ui.beginBody(body)
  var y = body.top + 6 - ui.scroll[pkFeeds]
  let startY = y
  for feed in feeds:
    let row = RectF(left: rect.left + 10, top: y, right: rect.right - 10, bottom: y + 50)
    # Aktiv-Schalter
    let box = RectF(left: row.left, top: y + 4, right: row.left + 18, bottom: y + 22)
    ui.gfx.setColor(Border)
    ui.gfx.strokeRect(box)
    if feed.enabled:
      ui.gfx.setColor(TextAccent)
      ui.gfx.fillRect(RectF(left: box.left + 4, top: box.top + 4, right: box.right - 4,
        bottom: box.bottom - 4))
    ui.register(box, Action(kind: akFeedToggle, arg: feed.id.int, arg2: ord(not feed.enabled)))
    ui.gfx.pushClip(RectF(left: row.left + 26, top: y, right: row.right - 34, bottom: y + 50))
    discard ui.drawText(row.left + 28, y + 3, 4000, feedName(feed), ufBody,
      if feed.enabled: TextMain else: TextMuted)
    if feed.lastError.len > 0:
      discard ui.drawText(row.left + 28, y + 26, 4000, feed.lastError, ufSmall, TextDanger)
    else:
      discard ui.drawText(row.left + 28, y + 26, 4000,
        &"{feed.articles} Artikel - {hostOf(feed.url)}", ufSmall, TextMuted)
    ui.gfx.popClip()
    ui.button(RectF(left: row.right - 28, top: y + 2, right: row.right, bottom: y + 26),
      "x", Action(kind: akFeedDelete, arg: feed.id.int), ufSmall, TextDanger)
    y += 54
  if feeds.len == 0:
    discard ui.drawText(rect.left + 12, y, rect.right - rect.left - 24, "Keine Feeds eingetragen.",
      ufBody, TextMuted)
    y += 30
  ui.endBody(body, y - startY + 12)
  # Hinzufuegen (fest am unteren Rand)
  ui.gfx.setColor(Border)
  ui.gfx.fillRect(RectF(left: rect.left, top: rect.bottom - addH, right: rect.right, bottom: rect.bottom - addH + 1))
  discard ui.drawText(rect.left + 12, rect.bottom - addH + 6, 400, "Feed-URL hinzufuegen", ufSmall, TextMuted)
  ui.textInput(RectF(left: rect.left + 10, top: rect.bottom - addH + 26, right: rect.right - 112,
    bottom: rect.bottom - 12), ui.feedUrl, ui.focus == fcFeedUrl, "https://...",
    Action(kind: akFocusFeedUrl))
  ui.button(RectF(left: rect.right - 104, top: rect.bottom - addH + 26, right: rect.right - 10,
    bottom: rect.bottom - 12), "Hinzufuegen", Action(kind: akAddFeed), ufBody)

const DaemonModeNames = ["Automatisch (lokal)", "Extern (HTTP)", "Aus"]

proc drawSettingsPanel*(ui: Ui, rect: RectF, settings: SettingsView) =
  ## Einstellungen: Schwelle, Zeitfenster, Verrottung, Polling-Intervall und feeddaemon
  ## (lokal, extern per URL und Token, aus). Der Inhalt scrollt.
  ui.beginPanel(rect, "Einstellungen")
  if ui.collapsed: return
  let body = RectF(left: rect.left + 1, top: rect.top + HeaderH, right: rect.right - 1, bottom: rect.bottom - 1)
  ui.clampScroll(body)
  ui.beginBody(body)
  type Row = tuple[label, value, hint: string]
  let rows: array[5, Row] = [
    (label: "Aehnlichkeits-Schwelle", value: &"{settings.threshold:.2f}",
     hint: "hoeher = nur engere Verwandtschaft (empfohlen 0.30)"),
    (label: "Zeitfenster", value: &"{settings.windowHours} h",
     hint: "Artikel ausserhalb dieses Abstands werden nicht verknuepft"),
    (label: "Verrottung nach", value: &"{settings.rotDays} Tagen",
     hint: "Frist ohne Nachfolger, bevor ein Thema verblasst"),
    (label: "Abruf-Intervall", value: &"{settings.intervalMin} min",
     hint: "Abstand der Feed-Abrufe"),
    (label: "Feeddaemon", value: DaemonModeNames[clamp(settings.daemonMode, 0, 2)],
     hint: if settings.daemonSource.len > 0: settings.daemonSource else: "Quelle der Artikel")]
  var y = body.top + 16 - ui.scroll[pkSettings]
  let startY = y
  for i, row in rows:
    discard ui.drawText(rect.left + 14, y, 260, row.label, ufBody, TextMain)
    discard ui.drawText(rect.left + 14, y + 22, 300, row.hint, ufSmall, TextMuted)
    let valueRight = rect.right - 14 - 2 * 32 - 8
    let valueWidth = ui.textWidth(row.value, ufTitle)
    discard ui.drawText(valueRight - valueWidth - 10, y + 4, 200, row.value, ufTitle, TextAccent)
    ui.button(RectF(left: rect.right - 14 - 64, top: y + 2, right: rect.right - 14 - 36,
      bottom: y + 30), "-", Action(kind: akSetting, arg: i, arg2: -1))
    ui.button(RectF(left: rect.right - 14 - 28, top: y + 2, right: rect.right - 14,
      bottom: y + 30), "+", Action(kind: akSetting, arg: i, arg2: 1))
    y += 66
  if settings.daemonMode == 1:
    discard ui.drawText(rect.left + 14, y - 6, 400, "Adresse des externen Daemons", ufSmall, TextMuted)
    ui.textInput(RectF(left: rect.left + 14, top: y + 14, right: rect.right - 14, bottom: y + 42),
      ui.daemonUrl, ui.focus == fcDaemonUrl, "https://host:8765", Action(kind: akFocusDaemonUrl))
    y += 52
    discard ui.drawText(rect.left + 14, y - 2, 400, "Token (gilt nur fuer die App myzel)", ufSmall, TextMuted)
    ui.textInput(RectF(left: rect.left + 14, top: y + 18, right: rect.right - 14, bottom: y + 46),
      ui.daemonToken, ui.focus == fcDaemonToken, "Token", Action(kind: akFocusDaemonToken),
      mask = true)
    y += 58
    ui.button(RectF(left: rect.left + 14, top: y, right: rect.right - 14, bottom: y + 28),
      "Zugang anfragen (statt Token eintippen)", Action(kind: akRequestAccess), ufSmall)
    y += 34
    if settings.pairStatus.len > 0:
      discard ui.drawText(rect.left + 14, y, rect.right - rect.left - 28, settings.pairStatus, ufSmall, TextAccent)
      y += 36
    ui.button(RectF(left: rect.left + 14, top: y, right: rect.right - 14, bottom: y + 28),
      (if settings.daemonInsecure: "Zertifikatsfehler ignorieren: ja" else: "Zertifikatsfehler ignorieren: nein"),
      Action(kind: akSetting, arg: 5, arg2: 1), ufSmall)
    y += 38
    ui.button(RectF(left: rect.left + 14, top: y, right: rect.right - 14, bottom: y + 30),
      "Uebernehmen und verbinden", Action(kind: akApplyDaemon), ufBody, TextAccent)
    y += 42
  discard ui.drawText(rect.left + 14, y + 6, rect.right - rect.left - 28,
    "Aenderungen wirken sofort und werden gespeichert.", ufSmall, TextMuted)
  y += 36
  ui.button(RectF(left: rect.left + 14, top: y, right: rect.right - 14, bottom: y + 30),
    "Debug-Protokoll oeffnen", Action(kind: akOpenDebug), ufBody)
  y += 40
  ui.endBody(body, y - startY + 32)

proc kindColor(k: EventKind): ColorF =
  case k
  of evNew: rgba(0.62, 0.88, 0.58)
  of evRot: rgba(0.92, 0.66, 0.40)
  of evInfo: TextMuted
  of evError: TextDanger

proc kindTag(k: EventKind): string =
  case k
  of evNew: "NEU"
  of evRot: "ROT"
  of evInfo: "INFO"
  of evError: "FEHLER"

proc drawDebugPanel*(ui: Ui, rect: RectF, log: EventLog) =
  ## Debug-Protokoll: neue Schlagzeilen, verrottende Themen und anderes Wichtiges,
  ## neueste Eintraege oben.
  ui.beginPanel(rect, "Debug-Protokoll")
  if ui.collapsed: return
  let body = RectF(left: rect.left + 1, top: rect.top + HeaderH, right: rect.right - 1, bottom: rect.bottom - 1)
  ui.clampScroll(body)
  ui.beginBody(body)
  var y = body.top + 8 - ui.scroll[pkDebug]
  let startY = y
  if log.entries.len == 0:
    y += ui.drawText(rect.left + 14, y, rect.right - rect.left - 28, "Noch keine Ereignisse.",
      ufBody, TextMuted)
  for i in countdown(log.entries.high, 0):
    let entry = log.entries[i]
    let top = y
    if top - startY > 20000: break   # sehr alte Eintraege nicht zeichnen
    discard ui.drawText(rect.left + 14, y, 70, entry.stamp, ufSmall, TextMuted)
    discard ui.drawText(rect.left + 76, y, 52, kindTag(entry.kind), ufSmall, kindColor(entry.kind))
    let h = ui.drawText(rect.left + 130, y, rect.right - rect.left - 146, entry.text, ufSmall, TextMain)
    y += max(h, 16) + 6
  ui.endBody(body, y - startY + 16)

proc drawStoryPanel*(ui: Ui, rect: RectF, items: seq[StoryItem], selectedId: int64,
    hue: float32, headline: string) =
  ## Story-Overlay: Chronologie eines Events (Ur-Meldung bis aktuell).
  ui.beginPanel(rect, "Story")
  if ui.collapsed: return
  let body = RectF(left: rect.left + 1, top: rect.top + HeaderH, right: rect.right - 1, bottom: rect.bottom - 1)
  ui.clampScroll(body)
  ui.beginBody(body)
  let dot = hsv(hue, 0.5, 1.0)
  let x0 = rect.left + 14
  let textX = rect.left + 36
  let textW = rect.right - textX - 14
  var y = body.top + 8 - ui.scroll[pkStory]
  let startY = y
  y += ui.drawText(x0, y, rect.right - rect.left - 28, headline, ufTitle, TextMain) + 4
  if items.len > 0:
    y += ui.drawText(x0, y, rect.right - rect.left - 28,
      &"{items.len} Artikel - {items[0].stamp} bis {items[^1].stamp}", ufSmall, TextMuted) + 12
  let lineTop = y
  var lineBottom = y
  for i, item in items:
    let sel = item.id == selectedId
    let top = y
    let slot = ui.hot.len  # Klickflaeche des Eintrags liegt UNTER seinen Buttons
    ui.register(ui.bodyClip,
      Action(kind: akStorySelect, arg: i))
    let slotValid = ui.hot.len > slot
    # Kopfzeile: Zeit, Quelle, Markierung
    var tag = ""
    if item.isFirst and items.len > 1: tag = "  - Ur-Meldung"
    elif item.isLast and items.len > 1: tag = "  - aktuell"
    let faded = 1.0'f32 - 0.6'f32 * item.rot
    let head = ui.drawText(textX, y, textW, item.stamp & "  " & item.source & tag, ufSmall,
      rgba(TextMuted.r, TextMuted.g, TextMuted.b, faded))
    y += head + 1
    let textHeight = ui.drawText(textX, y, textW, item.title, if sel: ufTitle else: ufBody,
      if sel: TextAccent else: rgba(TextMain.r, TextMain.g, TextMain.b, faded))
    y += textHeight + 2
    if sel:
      if item.summary.len > 0:
        y += ui.drawText(textX, y + 4, textW, firstSentences(item.summary, 3), ufSmall,
          TextMuted) + 8
      ui.button(RectF(left: textX, top: y + 2, right: textX + 150, bottom: y + 26),
        "Im Browser oeffnen", Action(kind: akStoryOpen, arg: i), ufSmall)
      y += 34
    # Knoten auf der Zeitachse
    let cy = top + 8
    ui.gfx.setColor(rgba(dot.r, dot.g, dot.b, 0.9 * faded))
    ui.gfx.fillEllipse(x0 + 6, cy, if sel: 6.5 else: 4.5, if sel: 6.5 else: 4.5)
    lineBottom = cy
    if slotValid:
      ui.hot[slot].r = RectF(left: rect.left + 4, top: top, right: rect.right - 4, bottom: y)
      ui.hot[slot].r.top = max(ui.hot[slot].r.top, ui.bodyClip.top)
      ui.hot[slot].r.bottom = min(ui.hot[slot].r.bottom, ui.bodyClip.bottom)
    y += 12
  # Zeitachse hinter den Knoten
  ui.gfx.setColor(rgba(dot.r, dot.g, dot.b, 0.35))
  ui.gfx.fillRect(RectF(left: x0 + 5.2'f32, top: lineTop + 8, right: x0 + 6.8'f32, bottom: lineBottom))
  ui.endBody(body, y - startY + 16)
