## The settings window: the shared glassui frame (tab bar, the feed list as the first tab, status line, OK / Cancel) and
## reader2's own tabs after it. New options get a tab of their own here; OK hands everything to the caller.
import std/[strutils, os, tables]
import winim/lean
from winim/inc/shellapi import ShellExecuteW
import glassui/[settingswindow, glassdialog]
import feedbackend, feedpair
import settings, daemonfeed
from winsys import isAutostart, setAutostart

const
  Width = 700'i32
  Height = 700'i32
  FieldX = 120'f32
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗

type SettingsResult* = object
  feeds*: seq[FeedRow]
  feedsChanged*: bool
  daemon*: DaemonSettings
  look*: LookSettings

var
  gWindow: SettingsWindow
  gOpen: bool
  gMode: int                    # 0 own fetching, 1 local daemon, 2 external daemon (= ord of the radio buttons)
  gUrl, gToken: string          # fixed-size edit buffers
  gInsecure, gTokenShown, gTestOk: bool
  gLook: LookSettings
  gDisplayFont: string          # reader's tab Display: free font name (fixed-size edit buffer)
  gFonts: seq[string]           # installed reading fonts (combo items)
  gOnLog: proc ()               # Display tab: the button "Fetch log" calls this (nil = no button)
  gSettingsFile: string         # Display tab: the file "Open settings.json" opens ("" = no button)
  gFontIndex: array[Column, int]   # chosen entry of gFonts per column
  gLayout: int
  gBlind: int                   # Display tab: index of BlindSearches
  gTheme: int                   # Display tab: index of Themes
  gReadView: int                # Display tab: index of ReadViews
  gDisplay: int                 # Display tab: index of Displays
  gAutostartName: string        # System tab: the Run-key entry ("" = no tab); the registry is the truth
  gAutostart: bool
  gTest: string
  gAppId: string                # whose token "Request access…" asks for (reader2 or reader)
  gPairId, gPairUrl: string     # a running access request ("" = none) and the address it went to
  gPairInsecure: bool
  gPairNext: int64              # GetTickCount64 of the next poll

proc chosen(): DaemonSettings =
  DaemonSettings(setting: [dsNever, dsAuto, dsRemote][gMode], url: normalizeDaemonUrl(fromBuffer(gUrl)),
                 token: fromBuffer(gToken).strip(), insecure: gInsecure)

proc runTest() =
  let d = chosen()
  if d.url.len == 0:
    gTestOk = false; gTest = CrossIcon & " Enter the address of the external FeedDaemon."
  else:
    let reason = checkRemote(d.url, d.token, d.insecure)
    gTestOk = reason.len == 0
    gTest = if gTestOk: CheckIcon & " Connection ok." else: CrossIcon & " Connection failed: " & reason
  gWindow.status = ""

proc startPairing() =
  ## "Request access…": the daemon answers a code; the user allows it on the server, pollPairing collects the token.
  let d = chosen()
  gWindow.status = ""
  gTestOk = false
  if d.url.len == 0:
    gTest = CrossIcon & " Enter the address of the external FeedDaemon."; return
  let started = pairStart(remoteCall, d.url, d.insecure, gAppId, getEnv("COMPUTERNAME"))
  if started.error.len > 0:
    gTest = CrossIcon & " Connection failed: " & started.error; return
  (gPairId, gPairUrl, gPairInsecure) = (started.requestId, d.url, d.insecure)
  gPairNext = GetTickCount64() + 2000
  gWindow.dialog.ticking = true   # redraw without input so the poll runs
  gTestOk = true
  gTest = "Code " & started.code & ": allow this request on the server (feeddaemonctl). Waiting …"

proc pollPairing() =
  # shortcut: polls on the UI thread like "Test connection" (fast on a LAN), a stalled server freezes the window for the HTTP timeout
  if gPairId.len == 0: return
  let check = pairCheck(remoteCall, gPairUrl, gPairInsecure, gPairId)
  gPairNext = GetTickCount64() + 2000
  if check.state in ["pending", "error"]: return
  gPairId = ""
  gWindow.dialog.ticking = false
  gTestOk = check.state == "approved"
  case check.state
  of "approved":
    gToken = toBuffer(check.token, 512)
    gMode = 2
    gTest = CheckIcon & " Access granted. Click OK to save."
  of "denied": gTest = CrossIcon & " The request was denied on the server."
  else: gTest = CrossIcon & " The request expired. Ask again."

proc drawDaemonTab(dialog: GlassDialog) =
  if gPairId.len > 0 and GetTickCount64() >= gPairNext:
    gPairNext = GetTickCount64() + 60_000   # not again before this poll has run
    dialog.runAfterFrame(pollPairing)
  let w = Width.float32 - 28
  if beginCard("##daemon", 14, ContentY, w, Height.float32 - ContentY - 78):
    cursor(14, 14); text("Where reader2 gets its stories from")
    cursor(14, 48); discard radio("Fetch the feeds itself##m0", gMode, 0)
    cursor(14, 78); discard radio("Local FeedDaemon when it runs, else itself##m1", gMode, 1)
    cursor(40, 104); help("The daemon fetches the feeds for all programs; reader2 only reads the result.", w - 60)
    cursor(14, 136); discard radio("External FeedDaemon over HTTP##m2", gMode, 2)
    const top = 172'f32
    cursor(40, top + 4); text("Address")
    cursor(FieldX, top); itemWidth(w - FieldX - 14); discard input("##daemonurl", gUrl)
    cursor(FieldX, top + 28); help("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel.", w - FieldX - 14)
    cursor(40, top + 64); text("Token")
    cursor(FieldX, top + 60); itemWidth(w - FieldX - 14 - 70); discard input("##daemontoken", gToken, password = not gTokenShown)
    cursor(w - 14 - 62, top + 60)
    if button((if gTokenShown: "Hide" else: "Show") & "##eye", 62, 0): gTokenShown = not gTokenShown
    cursor(FieldX, top + 86)
    beginDisabled(gPairId.len > 0)
    if button("Request access…", 150, 24):
      gTest = ""; gWindow.status = "Asking …"
      dialog.runAfterFrame(startPairing)
    endDisabled()
    cursor(FieldX + 160, top + 89); help("or: feeddaemon token create " & gAppId, w - FieldX - 14 - 160)
    cursor(FieldX, top + 114); discard checkbox("Ignore certificate errors (self-signed https)", gInsecure)
    cursor(w - 14 - 150, top + 152)
    if button("Test connection", 150, 32):
      gTest = ""; gWindow.status = "Testing …"
      dialog.runAfterFrame(runTest)   # the request blocks: show "Testing" first
    if gTest.len > 0:
      cursor(14, top + 158); textStatus(gTest, gTestOk, w - 14 - 150 - 28)
  endCard()

proc drawLookTab(dialog: GlassDialog) =
  discard dialog
  const
    ColumnNames: array[Column, string] = ["Quellen", "Titel", "Artikel"]
    Samples: array[Column, string] = ["Ars Technica   ·   Hacker News   ·   Lobsters",
      "Business jet carrying nine people crashes in Florida neighborhood",
      "Franz jagt im komplett verwahrlosten Taxi quer durch Bayern. Lesbarkeit hängt an Schrift, Größe und " &
      "Zeilenabstand – so sieht ein Absatz im Artikel aus."]
    FontX = 130'f32
    SizeX = 360'f32
  let w = Width.float32 - 28
  let h = Height.float32 - ContentY - 78
  if beginCard("##look", 14, ContentY, w, h):
    cursor(14, 14); discard checkbox("Bilder anzeigen", gLook.showImages)
    cursor(14, 44); discard checkbox("Volltext von der Webseite laden, wenn der Feed keinen enthält", gLook.pageText)
    cursor(14, 82); text("Layout")
    cursor(FontX, 80); discard radio("Drei Spalten##ly0", gLayout, 0)
    cursor(FontX + 150, 80); discard radio("Titelliste##ly1", gLayout, 1)
    cursor(FontX + 280, 80); discard radio("Magazin##ly2", gLayout, 2)
    cursor(FontX, 108)
    help(["Quellen | Titel | Artikel", "Breite Titelliste, ein Artikel öffnet sich an ihrer Stelle (Enter, Rücktaste zurück)",
          "Karten mit Bild, Titel und Anriss | Artikel"][gLayout], w - FontX - 14)
    # one row per column of the main window: font and size
    cursor(FontX, 140); help("Schrift")
    cursor(SizeX, 140); help("Größe (px)")
    for column in Column:
      let y = 162 + float32(ord(column)) * 36
      cursor(14, y + 4); text(ColumnNames[column])
      cursor(FontX, y); itemWidth(220); discard combo("##font" & $column, gFonts, gFontIndex[column])
      cursor(SizeX, y); itemWidth(120); discard spin("##size" & $column, gLook.fonts[column].size, FontSizes.a, FontSizes.b)
    cursor(14, 274); text("Zeilenabstand")
    cursor(FontX, 270); itemWidth(220); discard slider("##spacing", gLook.lineSpacing, LineSpacings.a, LineSpacings.b)
    cursor(FontX + 230, 274); help("im Artikel")
    # a live sample of each column in its font and size (the article also in its line spacing)
    cursor(14, 312); help("Vorschau")
    var y = 334'f32
    for column in Column:
      let name = if gFontIndex[column] in 0 ..< gFonts.len: gFonts[gFontIndex[column]] else: ""
      let face = font(fontFile(name))
      let size = gLook.fonts[column].size.float32
      let spacing = if column == colReading: gLook.lineSpacing.float32 / 100 else: 1.2
      cursor(14, y); help(ColumnNames[column])
      cursor(FontX, y)
      textFlow(Samples[column], w - FontX - 14, face, size, spacing)
      y += max(textFlowHeight(Samples[column], w - FontX - 14, face, size, spacing), 20) + 10
  endCard()

proc drawFileButtons() =
  ## settings.json and the fetch log, for the programs that have them.
  if gSettingsFile.len > 0:
    cursor(14, 464)
    if button("Open settings.json", 180, 32):   # the editor registered for .json
      discard ShellExecuteW(0, newWideCString("open"), newWideCString(gSettingsFile), nil, nil, SW_SHOWNORMAL)
  if gOnLog != nil:
    cursor(210, 464)
    if button("Fetch log", 140, 32): gOnLog()

proc drawDisplayTab(dialog: GlassDialog) =
  ## reader's tab: its one font (any installed name), the size in pt and the page text.
  discard dialog
  let w = Width.float32 - 28
  if beginCard("##display", 14, ContentY, w, Height.float32 - ContentY - 78):
    cursor(14, 18); text("Font")
    cursor(FieldX, 14); itemWidth(w - FieldX - 14); discard input("##displayfont", gDisplayFont)
    cursor(FieldX, 42); help("Name of an installed font, e.g. Cascadia Mono; an unknown name falls back to the default.", w - FieldX - 14)
    cursor(14, 80); text("Size (pt)")
    cursor(FieldX, 76); itemWidth(120); discard spin("##displaysize", gLook.fonts[colReading].size, 8, 40)
    cursor(14, 156); discard checkbox("Word wrap headlines (two lines per headline)", gLook.wrapHeadlines)
    cursor(14, 200); text("Feed list width (chars)")
    cursor(FieldX + 100, 196); itemWidth(120); discard spin("##navcols", gLook.navCols, NavCols.a, NavCols.b)
    cursor(14, 240); text("READ pane width (%)")
    cursor(FieldX + 100, 236); itemWidth(120); discard spin("##readpct", gLook.readPct, ReadPcts.a, ReadPcts.b)
    cursor(14, 280); discard checkbox("Bars of the last 24 hours next to each feed", gLook.feedBars)
    cursor(14, 308); discard checkbox("Feeds used often (clicks, reading time) move up in their folder", gLook.rankFeeds)
    cursor(14, 336); discard checkbox("Clicking a headline marks the headlines above it read", gLook.markAboveRead)
    cursor(14, 380); text("Feed search")
    cursor(FieldX + 100, 376); itemWidth(120)
    if combo("##blind", BlindSearches, gBlind): gLook.blindSearch = BlindSearches[gBlind]
    cursor(FieldX + 230, 380); help("well-known feed paths :add tries when a site names no feed", w - FieldX - 244)
    cursor(14, 424); text("Colours")
    cursor(FieldX + 100, 420); itemWidth(160)
    if combo("##theme", Themes, gTheme): gLook.theme = Themes[gTheme]
    drawFileButtons()
    cursor(FieldX + 150, 80); text("Display")
    cursor(FieldX + 230, 76); itemWidth(160)   # before READ view: its list opens over the rows below
    if combo("##display", Displays, gDisplay): gLook.density = gDisplay
    cursor(14, 120); text("READ view")
    cursor(FieldX + 230, 120); help("of the feeds without their own (v / the buttons below READ)", w - FieldX - 244)
    cursor(FieldX + 100, 116); itemWidth(120)   # last: its list opens over the rows below
    if combo("##readview", ReadViews, gReadView): gLook.readView = ReadViews[gReadView]
  endCard()

proc drawSystemTab(dialog: GlassDialog) =
  discard dialog
  if beginCard("##system", 14, ContentY, Width.float32 - 28, 80):
    cursor(14, 14); discard checkbox("Start with Windows", gAutostart)
    cursor(40, 42); help("starts when you sign in to Windows", Width.float32 - 80)
  endCard()

proc chosenLook(withDisplayFont: bool): LookSettings =
  ## The look as set in the tabs; `withDisplayFont`: the tab Display with its font field was shown.
  result = gLook
  result.layout = Layout(gLayout)
  for column in Column:
    if gFontIndex[column] in 0 ..< gFonts.len: result.fonts[column].font = gFonts[gFontIndex[column]]
  if withDisplayFont and fromBuffer(gDisplayFont).strip().len > 0: result.fonts[colReading].font = fromBuffer(gDisplayFont).strip()

proc showSettings*(owner: HWND, feeds: seq[FeedRow], daemon: DaemonSettings, look: LookSettings,
                   onOk: proc (r: SettingsResult), lookTab = true, displayTab = false, settingsFile = "",
                   appId = DaemonAppId, daemonInfo: seq[feedbackend.FeedInfo] = @[], onLog: proc () = nil, autostartName = "") =
  ## `daemonInfo`: the daemon's per-feed state (daemon mode); its check intervals are shown next to the feeds.
  ## Non-blocking (modal for the main window); `onOk` gets everything when the user accepts, Cancel changes nothing.
  ## `displayTab`: reader's tab Display (font name and size in pt of `look.fonts[colReading]`, `look.pageText`).
  ## `settingsFile`: the Display tab gets a button that opens this file in the default editor.
  ## `autostartName`: a tab System with "Start with Windows" (a per-user Run entry of that name).
  ## `lookTab` false: without the tab Darstellung (reader, which sets its look with commands); `look` comes back as given.
  if gOpen:
    discard SetForegroundWindow(gWindow.dialog.hwnd)
    return
  gOpen = true
  gMode = [1, 0, 2][ord(daemon.setting)]   # DaemonSetting order: dsAuto, dsNever, dsRemote
  gUrl = toBuffer(daemon.url, 512); gToken = toBuffer(daemon.token, 512)
  gInsecure = daemon.insecure; gTokenShown = false; gTest = ""
  gAppId = appId; gPairId = ""
  gLook = look
  gSettingsFile = settingsFile
  gOnLog = onLog
  gAutostartName = autostartName
  if autostartName.len > 0: gAutostart = isAutostart(autostartName)
  gLayout = ord(look.layout)
  gBlind = max(0, BlindSearches.find(look.blindSearch))
  gTheme = max(0, Themes.find(look.theme))
  gReadView = max(0, ReadViews.find(look.readView))
  gDisplay = look.density
  gDisplayFont = toBuffer(look.fonts[colReading].font, 128)
  gFonts = availableFonts()
  for column in Column: gFontIndex[column] = max(gFonts.find(look.fonts[column].font), 0)
  var spec = initSettingsSpec("Settings", Width, Height)
  spec.blocksOwner = true
  spec.feeds = feeds
  for info in daemonInfo:
    if info.intervalSec > 0: spec.feedIntervals[info.url] = info.intervalSec
  spec.userAgent = "reader2/0.1"
  spec.requireFeed = false
  spec.idleStatus = "Feeds that are deleted or switched off are removed with their stories when you press OK."
  spec.tabs = @[SettingsTab(id: "daemon", title: "FeedDaemon", draw: drawDaemonTab)]
  if lookTab: spec.tabs.add SettingsTab(id: "look", title: "Darstellung", draw: drawLookTab)
  if displayTab: spec.tabs.add SettingsTab(id: "display", title: "Display", draw: drawDisplayTab)
  if autostartName.len > 0: spec.tabs.add SettingsTab(id: "system", title: "System", draw: drawSystemTab)
  spec.onOk = proc (rows: seq[FeedRow], changed: bool): string =
    let d = chosen()
    if d.setting == dsRemote and d.url.len == 0: return "Enter the address of the external FeedDaemon (tab “FeedDaemon”)."
    if autostartName.len > 0 and gAutostart != isAutostart(autostartName): setAutostart(autostartName, gAutostart)
    onOk(SettingsResult(feeds: rows, feedsChanged: changed, daemon: d, look: chosenLook(displayTab)))
    ""
  spec.onClosed = proc (accepted: bool) = gOpen = false
  gWindow = openSettingsWindow(owner, spec)
