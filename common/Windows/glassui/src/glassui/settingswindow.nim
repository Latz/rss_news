## The frame of a program's settings window, the same for every program: a glass dialog with a tab bar, the feed list as the
## first tab, the program's own tabs after it, a status line, OK / Cancel and room for extra buttons on the left.
## A program supplies only what is its own: its tabs (each a `draw` proc that fills the content area), what OK does and what
## to do when the window is gone.
##
##   var spec = initSettingsSpec("Settings", 640, 530)
##   spec.feeds = rowsOfMyFeeds
##   spec.tabs = @[SettingsTab(id: "ai", title: "AI", draw: drawAiTab)]
##   spec.onOk = proc (feeds: seq[FeedRow], feedsChanged: bool): string = (save everything; "" = accepted, else the reason)
##   let window = openSettingsWindow(ownerHwnd, spec)
##
## The tabs draw inside the rectangle (14, ContentY, contentWidth(spec), contentHeight(spec)) -- usually one `beginCard`.
import std/tables
import winim/lean
import ./[glassdialog, imguilite, feededitor]
export glassdialog, imguilite, feededitor

const
  TabBarY* = 50'f32
  ContentY* = 88'f32           ## top of the card under the tab bar
  FooterHeight = 32'f32
  FooterMargin = 14'f32
  StatusRoom = 78'f32          ## below the content: status line, footer

type
  SettingsTab* = object
    id*: string                ## fixed (not translated): the selected tab survives a language switch
    title*: string
    draw*: proc (dialog: GlassDialog)

  SettingsSpec* = object
    title*: string
    width*, height*, offsetY*: int32     ## client size; offsetY = distance of the window from the top of its owner
    blocksOwner*: bool
    okText*, cancelText*: string
    feedsTitle*: string
    feeds*: seq[FeedRow]
    feedTexts*: FeedTexts
    userAgent*: string                   ## sent when a new feed is checked
    feedIntervals*: Table[string, int]   ## optional: feed address -> seconds between its checks, shown next to each feed
    feedOptions*: bool                   ## per feed a line with refresh interval and weight (FeedRow.refreshMinutes / weight)
    feedsProblem*: proc (title, message, url: string)   ## optional: a feed that could not be added needs more than the status line
    requireFeed*: bool                   ## OK is refused while the list has no valid feed
    noFeedsMessage*: string
    tabs*: seq[SettingsTab]              ## after the feed tab
    idleStatus*: string                  ## shown in the status line while there is no message
    footerLeft*: proc (dialog: GlassDialog, y: float32)  ## extra buttons, left of OK; they position themselves with `cursor`
    onOk*: proc (feeds: seq[FeedRow], feedsChanged: bool): string  ## "" = accepted (the window closes), else the reason (status line)
    onClosed*: proc (accepted: bool)

  SettingsWindow* = ref object
    dialog*: GlassDialog
    editor*: FeedEditor
    status*: string            ## the status line; tabs and the feed editor write their messages here
    spec: SettingsSpec
    accepted: bool

proc initSettingsSpec*(title: string, width, height: int32): SettingsSpec =
  SettingsSpec(title: title, width: width, height: height, offsetY: 40, okText: "OK", cancelText: "Cancel",
               feedsTitle: "Feeds", feedTexts: defaultFeedTexts(), requireFeed: true,
               noFeedsMessage: "At least one valid feed is needed (tab “Feeds”).")

proc contentWidth*(spec: SettingsSpec): float32 = spec.width.float32 - 28
proc contentHeight*(spec: SettingsSpec): float32 = spec.height.float32 - ContentY - StatusRoom

proc drawTabs(w: SettingsWindow, dialog: GlassDialog) =
  let spec = w.spec
  if not beginTabBar("##tabs", 16, TabBarY): return
  if beginTab(spec.feedsTitle & "##feeds"):
    w.editor.draw(dialog, 14, ContentY, contentWidth(spec), contentHeight(spec))
    if w.editor.status.len > 0:       # the editor's messages go to the window's status line
      w.status = w.editor.status
      w.editor.status = ""
    endTab()
  for tab in spec.tabs:
    if beginTab(tab.title & "##" & tab.id):
      tab.draw(dialog); endTab()
  endTabBar()

proc accept(w: SettingsWindow, dialog: GlassDialog) =
  ## OK: the window closes, or the status line says why not.
  let spec = w.spec
  let feeds = w.editor.result()
  if spec.requireFeed and feeds.len == 0:
    w.status = spec.noFeedsMessage
    return
  let problem = if spec.onOk != nil: spec.onOk(feeds, w.editor.changed) else: ""
  if problem.len > 0:
    w.status = problem
    return
  w.accepted = true
  dialog.requestClose()

proc drawContents(w: SettingsWindow, dialog: GlassDialog) =
  let spec = w.spec
  w.drawTabs(dialog)

  cursor(18, ContentY + contentHeight(spec) + 8)
  help(if w.status.len > 0: w.status else: spec.idleStatus, spec.width.float32 - 36)

  let footerY = spec.height.float32 - FooterMargin - FooterHeight
  if spec.footerLeft != nil: spec.footerLeft(dialog, footerY)
  cursor(spec.width.float32 - FooterMargin - 90 - 8 - 84, footerY)
  if button(spec.okText, 84, FooterHeight) or ctrlEnterPressed():   # Ctrl-Enter: OK from any field (Tab stays inside a tab's card)
    w.accept(dialog)
  sameLine()
  if button(spec.cancelText, 90, FooterHeight): dialog.requestClose()

proc openSettingsWindow*(owner: HWND, spec: SettingsSpec): SettingsWindow =
  ## Opens the window (returns at once; the program's message loop runs it). `onClosed(accepted)` is called when it is gone.
  let w = SettingsWindow(spec: spec)
  result = w
  w.editor = initFeedEditor(spec.feeds, spec.userAgent, spec.feedTexts)
  w.editor.onProblem = spec.feedsProblem
  w.editor.showOptions = spec.feedOptions
  w.editor.intervals = spec.feedIntervals
  w.dialog = openGlassDialog(owner, spec.title, spec.width, spec.height, spec.offsetY, spec.blocksOwner,
                             proc (dialog: GlassDialog) = drawContents(w, dialog),
                             onClosed = proc () =
                               if spec.onClosed != nil: spec.onClosed(w.accepted))
