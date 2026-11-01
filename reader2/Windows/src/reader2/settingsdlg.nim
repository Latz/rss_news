## The settings window: the shared glassui frame (tab bar, the feed list as the first tab, status line, OK / Cancel) and
## reader2's own tabs after it. New options get a tab of their own here; OK hands everything to the caller.
import std/strutils
import winim/lean
import glassui/settingswindow
import feedbackend
import settings, daemonfeed

const
  Width = 700'i32
  Height = 560'i32
  FieldX = 120'f32
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗

type SettingsResult* = object
  feeds*: seq[FeedRow]
  feedsChanged*: bool
  daemon*: DaemonSettings
  showImages*: bool

var
  gWindow: SettingsWindow
  gOpen: bool
  gMode: int                    # 0 own fetching, 1 local daemon, 2 external daemon (= ord of the radio buttons)
  gUrl, gToken: string          # fixed-size edit buffers
  gInsecure, gTokenShown, gTestOk: bool
  gShowImages: bool
  gTest: string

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

proc drawDaemonTab(dialog: GlassDialog) =
  let w = Width.float32 - 28
  if beginCard("##daemon", 14, ContentY, w, Height.float32 - ContentY - 78):
    cursor(14, 14); text("Where reader2 gets its stories from")
    cursor(14, 48); discard radio("Fetch the feeds itself##m0", gMode, 0)
    cursor(14, 78); discard radio("Local FeedDaemon when it runs, else itself##m1", gMode, 1)
    cursor(40, 104); help("The daemon fetches the feeds for all programs; reader2 only reads the result.", w - 60)
    cursor(14, 136); discard radio("External FeedDaemon over HTTP##m2", gMode, 2)
    let top = 172'f32
    cursor(40, top + 4); text("Address")
    cursor(FieldX, top); itemWidth(w - FieldX - 14); discard input("##daemonurl", gUrl)
    cursor(FieldX, top + 28); help("e.g. http://server:8765 – over the internet use https or a VPN/SSH tunnel.", w - FieldX - 14)
    cursor(40, top + 64); text("Token")
    cursor(FieldX, top + 60); itemWidth(w - FieldX - 14 - 70); discard input("##daemontoken", gToken, password = not gTokenShown)
    cursor(w - 14 - 62, top + 60)
    if button((if gTokenShown: "Hide" else: "Show") & "##eye", 62, 0): gTokenShown = not gTokenShown
    cursor(FieldX, top + 88); help("Created on the server with: feeddaemon token create reader2", w - FieldX - 14)
    cursor(FieldX, top + 114); discard checkbox("Ignore certificate errors (self-signed https)", gInsecure)
    cursor(w - 14 - 150, top + 152)
    if button("Test connection", 150, 32):
      gTest = ""; gWindow.status = "Testing …"
      dialog.runAfterFrame(runTest)   # the request blocks: show "Testing" first
    if gTest.len > 0:
      cursor(14, top + 158); textStatus(gTest, gTestOk, w - 14 - 150 - 28)
  endCard()

proc drawLookTab(dialog: GlassDialog) =
  let w = Width.float32 - 28
  if beginCard("##look", 14, ContentY, w, Height.float32 - ContentY - 78):
    cursor(14, 14); discard checkbox("Bilder anzeigen", gShowImages)
    cursor(40, 42); help("Pictures of the story (feed and article page) above the text in the reading pane.", w - 60)
  endCard()

proc showSettings*(owner: HWND, feeds: seq[FeedRow], daemon: DaemonSettings, showImages: bool,
                   onOk: proc (r: SettingsResult)) =
  ## Non-blocking (modal for the main window); `onOk` gets everything when the user accepts, Cancel changes nothing.
  if gOpen:
    discard SetForegroundWindow(gWindow.dialog.hwnd)
    return
  gOpen = true
  gMode = [1, 0, 2][ord(daemon.setting)]   # DaemonSetting order: dsAuto, dsNever, dsRemote
  gUrl = toBuffer(daemon.url, 512); gToken = toBuffer(daemon.token, 512)
  gInsecure = daemon.insecure; gTokenShown = false; gTest = ""
  gShowImages = showImages
  var spec = initSettingsSpec("Settings", Width, Height)
  spec.blocksOwner = true
  spec.feeds = feeds
  spec.userAgent = "reader2/0.1"
  spec.requireFeed = false
  spec.idleStatus = "Feeds that are deleted or switched off are removed with their stories when you press OK."
  spec.tabs = @[SettingsTab(id: "daemon", title: "FeedDaemon", draw: drawDaemonTab),
                SettingsTab(id: "look", title: "Darstellung", draw: drawLookTab)]
  spec.onOk = proc (rows: seq[FeedRow], changed: bool): string =
    let d = chosen()
    if d.setting == dsRemote and d.url.len == 0: return "Enter the address of the external FeedDaemon (tab “FeedDaemon”)."
    onOk(SettingsResult(feeds: rows, feedsChanged: changed, daemon: d, showImages: gShowImages))
    ""
  spec.onClosed = proc (accepted: bool) = gOpen = false
  gWindow = openSettingsWindow(owner, spec)
