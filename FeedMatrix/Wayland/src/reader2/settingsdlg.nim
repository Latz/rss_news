## The settings window on Qt: the twin of reader2/Windows/src/reader2/settingsdlg.nim with the tabs FeedMatrix uses --
## Feeds (the subscriptions: switch on / off, name, address, the daemon's check interval; a new address is checked
## before it is added; OPML import / export), FeedDaemon (own fetching, local or external daemon, token pairing,
## connection test), Display (font, size, READ view, panes, colours) and System (autostart). OK hands
## everything to the caller; Cancel changes nothing. Modal while open (the main window keeps painting).
##
## Input:  the feeds, daemon and look settings to show, and what to do with the result (onOk).
## Output: a SettingsResult to that proc after OK: feeds and whether they changed, daemon, look. intervalText: seconds as
##         a short text.
import std/[strutils, os, tables, osproc]
import nimqt
import nimqt/[qdialog, qwidget, qtabwidget, qtablewidget, qheaderview, qabstractitemview, qboxlayout,
              qformlayout, qlineedit, qpushbutton, qradiobutton, qcheckbox, qspinbox, qcombobox, qfontcombobox, qlabel,
              qdialogbuttonbox, qtimer, qobject, qfont, qabstractbutton, qstringlist, qbuttongroup]
import nimqt/tools/signals
import feedcore/[feedrules, fetcher]
from feedcore/opml import opmlFeedRows, toOpml
import feedbackend, feedpair
import ../../../../reader2/Windows/src/reader2/settings
import ../../../../reader2/Windows/src/reader2/daemonfeed
from ../../../common/src/feedmatrix/prefs/theme import AutoTheme
from winsys import isAutostart, setAutostart

nimqt.init

const
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗
  ColOn = 0
  ColName = 1
  ColUrl = 2
  ColInterval = 3

type SettingsResult* = object
  feeds*: seq[FeedRow]
  feedsChanged*: bool
  daemon*: DaemonSettings
  look*: LookSettings

var
  dialogOpen: pointer           # the SettingsDialog while it is open
  gAppId: string
  gPairId, gPairUrl: string     # a running access request ("" = none) and the address it went to
  gPairInsecure: bool
  gOriginal: seq[FeedRow]

inheritQObject(SettingsDialog, QDialog):
  var sdTable: ptr QTableWidget
  var sdNewUrl: ptr QLineEdit
  var sdFeedStatus: ptr QLabel
  var sdModeOwn: ptr QRadioButton
  var sdModeLocal: ptr QRadioButton
  var sdModeRemote: ptr QRadioButton
  var sdUrl: ptr QLineEdit
  var sdToken: ptr QLineEdit
  var sdInsecure: ptr QCheckBox
  var sdShowToken: ptr QPushButton
  var sdRequestAccess: ptr QPushButton
  var sdTest: ptr QLabel
  var sdPairTimer: ptr QTimer
  var sdFontBox: ptr QFontComboBox
  var sdSizeBox: ptr QSpinBox
  var sdNavCols: ptr QSpinBox
  var sdReadPct: ptr QSpinBox
  var sdReadView: ptr QComboBox
  var sdWrapHeadlines: ptr QCheckBox
  var sdFeedBars: ptr QCheckBox
  var sdRankFeeds: ptr QCheckBox
  var sdBlind: ptr QComboBox
  var sdTheme: ptr QComboBox
  var sdAutostart: ptr QCheckBox
  var sdSettingsFile: string
  var sdLogCallback: proc ()
  slot_defer on_add(): addRow(this)
  slot_defer on_remove(): removeRow(this)
  slot_defer on_import(): importOpmlFile(this)
  slot_defer on_export(): exportOpmlFile(this)
  slot_defer on_show_token(): toggleToken(this)
  slot_defer on_test(): runTest(this)
  slot_defer on_request(): startPairing(this)
  slot_defer on_pair_poll(): pollPairing(this)
  slot_defer on_open_file(): openSettingsFile(this)
  slot_defer on_fetch_log(): runLog(this)

template settingsDialog(): ptr SettingsDialog =
  ## The open settings window.
  ## Input:  none (dialogOpen)
  ## Output: the window, nil = closed
  cast[ptr SettingsDialog](dialogOpen)

proc runLog(this: ptr SettingsDialog) =
  ## "Fetch log" was pressed.
  ## Input:  this: the settings window
  ## Output: the callback given to showSettings called
  let callback = this.sdLogCallback
  if callback != nil: callback()

proc setDialogParent(dialog, owner: pointer) {.importcpp: "((QWidget*)#)->setParent((QWidget*)#, Qt::Dialog)", header: "<QWidget>".}
  ## Makes a dialog belong to a window.
  ## Input:  dialog, owner: both QWidget*
  ## Output: none

# ---------------------------------------------------------------- Feeds tab
proc cellText(this: ptr SettingsDialog, row, column: int): string =
  ## The text of a table cell.
  ## Input:  this: the settings window; row, column: the cell
  ## Output: the text, "" for an empty cell
  let item = this.sdTable.item(row.cint, column.cint)
  if item == nil: "" else: $item.text()

proc intervalText*(seconds: int): string =
  ## "15 min", "3 h", "1 d": the gap between two checks (as glassui's feed editor on Windows).
  ## Input:  seconds: the gap, 0 = unknown
  ## Output: the text, "" = unknown
  if seconds <= 0: ""
  elif seconds < 3600: $max(1, (seconds + 30) div 60) & " min"
  elif seconds < 86400: $((seconds + 1800) div 3600) & " h"
  else: $((seconds + 43200) div 86400) & " d"

proc putRow(this: ptr SettingsDialog, row: int, feed: FeedRow, intervalSec: int) =
  ## Fills a row of the feed table.
  ## Input:  this: the settings window; row: its index; feed: the feed; intervalSec: how often it is checked, 0 = unknown
  ## Output: the row's cells
  let on = newQTableWidgetItem()
  on.setFlags(newQFlags[Qt_ItemFlag]([ItemIsUserCheckable, ItemIsEnabled, ItemIsSelectable]))
  on.setCheckState(if feed.enabled: Checked else: Unchecked)
  this.sdTable.setItem(row.cint, ColOn.cint, on)
  this.sdTable.setItem(row.cint, ColName.cint, newQTableWidgetItem(Q feed.name))
  let address = newQTableWidgetItem(Q feed.url)   # read-only: rows() finds the feed's folder and options by it
  address.setFlags(newQFlags[Qt_ItemFlag]([ItemIsEnabled, ItemIsSelectable]))
  this.sdTable.setItem(row.cint, ColUrl.cint, address)
  let every = newQTableWidgetItem(Q intervalText(intervalSec))
  every.setFlags(newQFlags[Qt_ItemFlag]([ItemIsEnabled, ItemIsSelectable]))
  this.sdTable.setItem(row.cint, ColInterval.cint, every)

proc rows(this: ptr SettingsDialog): seq[FeedRow] =
  ## The table as feed rows; name, category and per-feed options of an existing feed are carried through.
  ## Input:  this: the settings window
  ## Output: the feeds in the table's order
  for row in 0 ..< this.sdTable.rowCount().int:
    let url = this.cellText(row, ColUrl)
    var feed = FeedRow(url: url, enabled: this.sdTable.item(row.cint, ColOn.cint).checkState() == Checked)
    for original in gOriginal:
      if original.url == url:
        feed.category = original.category
        feed.refreshMinutes = original.refreshMinutes
        feed.weight = original.weight
    feed.name = this.cellText(row, ColName).strip()
    if feed.name.len == 0: feed.name = feedNameFromUrl(url)
    result.add feed

proc processEvents() {.importcpp: "QCoreApplication::processEvents()", header: "<QCoreApplication>".}
  ## Lets Qt draw and handle what is waiting.
  ## Input:  none
  ## Output: none
proc waitCursor() {.importcpp: "QGuiApplication::setOverrideCursor(QCursor(Qt::WaitCursor))", header: "<QGuiApplication>".}
  ## Shows the waiting mouse pointer.
  ## Input:  none
  ## Output: none
proc normalCursor() {.importcpp: "QGuiApplication::restoreOverrideCursor()", header: "<QGuiApplication>".}
  ## Ends waitCursor.
  ## Input:  none
  ## Output: none
proc pickSaveFile(parent: pointer): cstring {.importcpp:
  "strdup(QFileDialog::getSaveFileName((QWidget*)#, QString(), \"feeds.opml\", \"OPML (*.opml *.xml);;All files (*)\").toUtf8().constData())",
  header: "<QFileDialog>".}
  ## Asks where to save an OPML file.
  ## Input:  parent: the window it lies over (QWidget*)
  ## Output: the path, "" = cancelled; the caller frees it with c_free
proc pickOpenFile(parent: pointer): cstring {.importcpp:
  "strdup(QFileDialog::getOpenFileName((QWidget*)#, QString(), QString(), \"OPML (*.opml *.xml);;All files (*)\").toUtf8().constData())",
  header: "<QFileDialog>".}
  ## Asks which OPML file to open.
  ## Input:  parent: the window it lies over (QWidget*)
  ## Output: the path, "" = cancelled; the caller frees it with c_free
proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}
  ## Frees a string made by strdup.
  ## Input:  p: the string
  ## Output: none

proc addableUrl(this: ptr SettingsDialog, url: string): bool =
  ## Form and duplicate check (no network): a valid http(s) address that is not in the list yet (feedrules' rules).
  ## Input:  this: the settings window; url: the address
  ## Output: true: it can be added
  let before = cleanFeedRows(this.rows()).len
  cleanFeedRows(this.rows() & FeedRow(url: url, enabled: true)).len > before

proc addRow(this: ptr SettingsDialog) =
  ## Only a feed that answers and parses is added (feedcore.checkFeed), at the top, named after the feed's own title.
  ## Input:  this: the settings window (sdNewUrl)
  ## Output: the feed in the table's first row, or the problem in sdFeedStatus
  var url = ($this.sdNewUrl.text()).strip()
  if url.len == 0: return
  if "://" notin url: url = "https://" & url
  let texts = defaultFeedTexts()
  if not this.addableUrl(url):
    this.sdFeedStatus.setText(Q(CrossIcon & " " & texts.invalidOrDuplicate))
    return
  this.sdFeedStatus.setText(Q texts.checking)
  processEvents()                       # show "Checking" before the request blocks
  waitCursor()
  let outcome = checkFeed(url, 10, "feedmatrix/0.1", "")
  normalCursor()
  let problem = feedCheckMessage(outcome.status, texts)
  if problem.len > 0:
    this.sdFeedStatus.setText(Q(CrossIcon & " " & texts.notAdded & ": " & problem))
    return
  let name = outcome.title.splitWhitespace().join(" ")
  this.sdTable.insertRow(0)
  this.putRow(0, FeedRow(url: url, name: if name.len > 0: name else: feedNameFromUrl(url), enabled: true), 0)
  this.sdTable.scrollToTop()
  this.sdNewUrl.clear()
  this.sdFeedStatus.setText(Q(CheckIcon & " " & texts.found.replace("{0}", if name.len > 0: name else: feedNameFromUrl(url))))

proc chooseFile(this: ptr SettingsDialog, save: bool): string =
  ## Asks for an OPML file.
  ## Input:  this: the settings window; save: true = to write it
  ## Output: the path, "" = cancelled
  let path = if save: pickSaveFile(cast[pointer](this)) else: pickOpenFile(cast[pointer](this))
  result = $path
  c_free(path)

proc importOpmlFile(this: ptr SettingsDialog) =
  ## Feeds not in the list yet go to its end, switched on; OK saves them (as the Windows feed editor).
  ## Input:  this: the settings window
  ## Output: the feeds in the table, the outcome in sdFeedStatus
  let path = this.chooseFile(save = false)
  if path.len == 0: return
  let texts = defaultFeedTexts()
  var incoming: seq[FeedRow]
  try: incoming = opmlFeedRows(readFile(path))
  except IOError as error:
    this.sdFeedStatus.setText(Q(CrossIcon & " " & texts.fileFailed & error.msg))
    return
  let current = this.rows()
  let before = cleanFeedRows(current).len
  let cleaned = cleanFeedRows(current & incoming)
  for added in cleaned[before .. ^1]:
    let row = this.sdTable.rowCount().int
    this.sdTable.insertRow(row.cint)
    var feed = added
    feed.enabled = true
    gOriginal.add feed                  # rows() carries its folder (category) through
    this.putRow(row, feed, 0)
  this.sdFeedStatus.setText(Q(if cleaned.len > before: CheckIcon & " " & texts.imported.replace("{0}", $(cleaned.len - before))
                              else: texts.nothingImported))

proc exportOpmlFile(this: ptr SettingsDialog) =
  ## What the list shows now (also unsaved edits and switched-off feeds).
  ## Input:  this: the settings window
  ## Output: the file, the outcome in sdFeedStatus
  let path = this.chooseFile(save = true)
  if path.len == 0: return
  let texts = defaultFeedTexts()
  let rows = cleanFeedRows(this.rows())
  try:
    writeFile(path, toOpml(rows))
    this.sdFeedStatus.setText(Q(CheckIcon & " " & texts.exported.replace("{0}", $rows.len)))
  except IOError as error:
    this.sdFeedStatus.setText(Q(CrossIcon & " " & texts.fileFailed & error.msg))

proc removeRow(this: ptr SettingsDialog) =
  ## Removes the selected feed from the table; OK saves it.
  ## Input:  this: the settings window
  ## Output: the table without the row
  let row = this.sdTable.currentRow()
  if row >= 0: this.sdTable.removeRow(row)

proc feedsTab(this: ptr SettingsDialog, feeds: seq[FeedRow], daemonInfo: seq[feedbackend.FeedInfo]): ptr QWidget =
  ## Builds the tab Feeds.
  ## Input:  this: the settings window; feeds: the feeds; daemonInfo: the daemon's check intervals
  ## Output: the page
  var intervals = initTable[string, int]()
  for info in daemonInfo:
    if info.intervalSec > 0: intervals[info.url] = info.intervalSec
  this.sdTable = newQTableWidget(feeds.len.cint, 4.cint)
  let labels = newQStringList()
  for label in ["On", "Name", "Address", "Checked every"]: labels.append(Q label)
  this.sdTable.setHorizontalHeaderLabels(labels)
  this.sdTable.setSelectionBehavior(QAbstractItemView_SelectionBehavior.SelectRows)
  this.sdTable.verticalHeader().hide()
  this.sdTable.horizontalHeader().setSectionResizeMode(ColUrl.cint, QHeaderView_ResizeMode.Stretch)
  this.sdTable.setColumnWidth(ColName.cint, 200)
  for row, feed in feeds: this.putRow(row, feed, intervals.getOrDefault(feed.url))
  this.sdNewUrl = newQLineEdit()
  this.sdNewUrl.setPlaceholderText(Q "https://example.org/feed.xml")
  let add = newQPushButton(Q "Add")
  let remove = newQPushButton(Q "Remove selected")
  connect(cast[ptr QObject](add), SIGNAL "clicked()", cast[ptr QObject](this), SLOT "on_add()")
  connect(cast[ptr QObject](this.sdNewUrl), SIGNAL "returnPressed()", cast[ptr QObject](this), SLOT "on_add()")
  connect(cast[ptr QObject](remove), SIGNAL "clicked()", cast[ptr QObject](this), SLOT "on_remove()")
  let line = newQHBoxLayout()
  line.addWidget(cast[ptr QWidget](this.sdNewUrl))
  line.addWidget(cast[ptr QWidget](add))
  line.addWidget(cast[ptr QWidget](remove))
  let texts = defaultFeedTexts()
  let importButton = newQPushButton(Q texts.importOpml)
  let exportButton = newQPushButton(Q texts.exportOpml)
  connect(cast[ptr QObject](importButton), SIGNAL "clicked()", cast[ptr QObject](this), SLOT "on_import()")
  connect(cast[ptr QObject](exportButton), SIGNAL "clicked()", cast[ptr QObject](this), SLOT "on_export()")
  let opmlLine = newQHBoxLayout()
  opmlLine.addWidget(cast[ptr QWidget](importButton))
  opmlLine.addWidget(cast[ptr QWidget](exportButton))
  opmlLine.addStretch()
  this.sdFeedStatus = newQLabel(Q "Feeds that are deleted or switched off are removed with their stories when you press OK.")
  this.sdFeedStatus.setWordWrap(true)
  let page = newQWidget()
  let layout = newQVBoxLayout()
  layout.addWidget(cast[ptr QWidget](this.sdTable))
  layout.addLayout(cast[ptr QLayout](line))
  layout.addLayout(cast[ptr QLayout](opmlLine))
  layout.addWidget(cast[ptr QWidget](this.sdFeedStatus))
  page.setLayout(cast[ptr QLayout](layout))
  page

# ---------------------------------------------------------------- FeedDaemon tab
proc chosen(this: ptr SettingsDialog): DaemonSettings =
  ## The settings of the tab FeedDaemon as they are now.
  ## Input:  this: the settings window
  ## Output: the settings
  let setting = if this.sdModeOwn.isChecked(): dsNever elif this.sdModeRemote.isChecked(): dsRemote else: dsAuto
  DaemonSettings(setting: setting, url: normalizeDaemonUrl($this.sdUrl.text()), token: ($this.sdToken.text()).strip(),
                 insecure: this.sdInsecure.isChecked())

proc toggleToken(this: ptr SettingsDialog) =
  ## Shows the token in plain text or hides it again.
  ## Input:  this: the settings window
  ## Output: the field and its button
  let shown = this.sdToken.echoMode() == QLineEdit_EchoMode.Normal
  this.sdToken.setEchoMode(if shown: QLineEdit_EchoMode.Password else: QLineEdit_EchoMode.Normal)
  this.sdShowToken.setText(Q(if shown: "Show" else: "Hide"))

proc say(this: ptr SettingsDialog, ok: bool, text: string) =
  ## Shows a result in the tab FeedDaemon.
  ## Input:  this: the settings window; ok: true = check mark, false = cross; text: the message
  ## Output: sdTest
  this.sdTest.setText(Q((if ok: CheckIcon else: CrossIcon) & " " & text))

proc runTest(this: ptr SettingsDialog) =
  ## "Test connection": asks the external daemon once.
  ## Input:  this: the settings window
  ## Output: the outcome in sdTest
  let d = this.chosen()
  if d.url.len == 0: this.say(false, "Enter the address of the external FeedDaemon."); return
  let reason = checkRemote(d.url, d.token, d.insecure)
  if reason.len == 0: this.say(true, "Connection ok.") else: this.say(false, "Connection failed: " & reason)

proc startPairing(this: ptr SettingsDialog) =
  ## "Request access…": the daemon answers a code; the user allows it on the server, the poll collects the token.
  ## Input:  this: the settings window
  ## Output: gPairId, gPairUrl, gPairInsecure and the poll timer, or the problem in sdTest
  let d = this.chosen()
  if d.url.len == 0: this.say(false, "Enter the address of the external FeedDaemon."); return
  let started = pairStart(remoteCall, d.url, d.insecure, gAppId, getEnv("HOSTNAME", "linux"))
  if started.error.len > 0: this.say(false, "Connection failed: " & started.error); return
  (gPairId, gPairUrl, gPairInsecure) = (started.requestId, d.url, d.insecure)
  this.sdRequestAccess.setEnabled(false)
  this.say(true, "Code " & started.code & ": allow this request on the server (feeddaemonctl). Waiting …")
  this.sdPairTimer.start(2000)

proc pollPairing(this: ptr SettingsDialog) =
  ## Asks whether the access request was answered.
  ## Input:  this: the settings window
  ## Output: the token in sdToken or the problem in sdTest; nothing while it waits
  if gPairId.len == 0: return
  let check = pairCheck(remoteCall, gPairUrl, gPairInsecure, gPairId)
  if check.state in ["pending", "error"]: return
  gPairId = ""
  this.sdPairTimer.stop()
  this.sdRequestAccess.setEnabled(true)
  case check.state
  of "approved":
    this.sdToken.setText(Q check.token)
    this.sdModeRemote.setChecked(true)
    this.say(true, "Access granted. Click OK to save.")
  of "denied": this.say(false, "The request was denied on the server.")
  else: this.say(false, "The request expired. Ask again.")

proc daemonTab(this: ptr SettingsDialog, daemon: DaemonSettings): ptr QWidget =
  ## Builds the tab FeedDaemon.
  ## Input:  this: the settings window; daemon: the settings
  ## Output: the page
  let group = newQButtonGroup(cast[ptr QObject](this))
  this.sdModeOwn = newQRadioButton(Q "Fetch the feeds itself")
  this.sdModeLocal = newQRadioButton(Q "Local FeedDaemon when it runs, else itself")
  this.sdModeRemote = newQRadioButton(Q "External FeedDaemon over HTTP")
  for button in [this.sdModeOwn, this.sdModeLocal, this.sdModeRemote]: group.addButton(cast[ptr QAbstractButton](button), -1)
  case daemon.setting
  of dsNever: this.sdModeOwn.setChecked(true)
  of dsRemote: this.sdModeRemote.setChecked(true)
  else: this.sdModeLocal.setChecked(true)
  this.sdUrl = newQLineEdit(Q daemon.url)
  this.sdUrl.setPlaceholderText(Q "http://server:8765")
  this.sdToken = newQLineEdit(Q daemon.token)
  this.sdToken.setEchoMode(QLineEdit_EchoMode.Password)
  this.sdShowToken = newQPushButton(Q "Show")
  this.sdRequestAccess = newQPushButton(Q "Request access …")
  this.sdInsecure = newQCheckBox(Q "Ignore certificate errors (self-signed https)")
  this.sdInsecure.setChecked(daemon.insecure)
  let testButton = newQPushButton(Q "Test connection")
  this.sdTest = newQLabel()
  this.sdTest.setWordWrap(true)
  this.sdPairTimer = newQTimer(cast[ptr QObject](this))
  let me = cast[ptr QObject](this)
  connect(cast[ptr QObject](this.sdShowToken), SIGNAL "clicked()", me, SLOT "on_show_token()")
  connect(cast[ptr QObject](this.sdRequestAccess), SIGNAL "clicked()", me, SLOT "on_request()")
  connect(cast[ptr QObject](testButton), SIGNAL "clicked()", me, SLOT "on_test()")
  connect(cast[ptr QObject](this.sdPairTimer), SIGNAL "timeout()", me, SLOT "on_pair_poll()")
  let tokenLine = newQHBoxLayout()
  tokenLine.addWidget(cast[ptr QWidget](this.sdToken))
  tokenLine.addWidget(cast[ptr QWidget](this.sdShowToken))
  let form = newQFormLayout()
  form.addRow(Q "Address", cast[ptr QWidget](this.sdUrl))
  form.addRow(Q "Token", cast[ptr QLayout](tokenLine))
  form.addRow(Q "", cast[ptr QWidget](this.sdRequestAccess))
  form.addRow(Q "", cast[ptr QWidget](newQLabel(Q("or: feeddaemon token create " & gAppId))))
  form.addRow(Q "", cast[ptr QWidget](this.sdInsecure))
  form.addRow(Q "", cast[ptr QWidget](testButton))
  let layout = newQVBoxLayout()
  let title = newQLabel(Q "Where FeedMatrix gets its stories from")
  layout.addWidget(cast[ptr QWidget](title))
  layout.addWidget(cast[ptr QWidget](this.sdModeOwn))
  layout.addWidget(cast[ptr QWidget](this.sdModeLocal))
  let helpText = newQLabel(Q "The daemon fetches the feeds for all programs; FeedMatrix only reads the result.")
  helpText.setWordWrap(true)
  layout.addWidget(cast[ptr QWidget](helpText))
  layout.addWidget(cast[ptr QWidget](this.sdModeRemote))
  layout.addLayout(cast[ptr QLayout](form))
  layout.addWidget(cast[ptr QWidget](this.sdTest))
  layout.addStretch()
  let page = newQWidget()
  page.setLayout(cast[ptr QLayout](layout))
  page

# ---------------------------------------------------------------- Display tab
proc openSettingsFile(this: ptr SettingsDialog) =
  ## The editor the desktop has for .json (xdg-open hands it to KDE's / GNOME's choice).
  ## Input:  this: the settings window (sdSettingsFile)
  ## Output: the editor; errors are ignored
  try: discard startProcess("xdg-open", args = [this.sdSettingsFile], options = {poUsePath, poDaemon})
  except CatchableError: discard

proc spin(low, high, value: int): ptr QSpinBox =
  ## A number field.
  ## Input:  low, high: its range; value: its number
  ## Output: the field
  result = newQSpinBox()
  result.setRange(low.cint, high.cint)
  result.setValue(value.cint)

proc check(text: string, on: bool): ptr QCheckBox =
  ## A check box.
  ## Input:  text: its label; on: true = checked
  ## Output: the check box
  result = newQCheckBox(Q text)
  result.setChecked(on)

proc displayTab(this: ptr SettingsDialog, look: LookSettings): ptr QWidget =
  ## Builds the tab Display.
  ## Input:  this: the settings window; look: the settings
  ## Output: the page
  this.sdFontBox = newQFontComboBox()
  this.sdFontBox.setFontFilters(newQFlags[QFontComboBox_FontFilter](MonospacedFonts))
  this.sdFontBox.setEditable(true)
  this.sdFontBox.setCurrentText(Q look.fonts[colReading].font)
  this.sdSizeBox = spin(8, 40, look.fonts[colReading].size)
  this.sdReadView = newQComboBox()
  for name in ReadViews: this.sdReadView.addItem(Q name)
  this.sdReadView.setCurrentIndex(max(0, ReadViews.find(look.readView)).cint)
  this.sdReadView.setToolTip(Q "of the feeds without their own (v / the buttons below READ)")
  this.sdWrapHeadlines = check("Word wrap headlines (two lines per headline)", look.wrapHeadlines)
  this.sdNavCols = spin(NavCols.a, NavCols.b, look.navCols)
  this.sdReadPct = spin(ReadPcts.a, ReadPcts.b, look.readPct)
  this.sdFeedBars = check("Bars of the last 24 hours next to each feed", look.feedBars)
  this.sdRankFeeds = check("Feeds used often (clicks, reading time) move up in their folder", look.rankFeeds)
  this.sdBlind = newQComboBox()
  for name in BlindSearches: this.sdBlind.addItem(Q name)
  this.sdBlind.setCurrentIndex(max(0, BlindSearches.find(look.blindSearch)).cint)
  this.sdTheme = newQComboBox()
  this.sdTheme.addItem(Q(AutoTheme & "  (follows the desktop)"))
  for name in Themes: this.sdTheme.addItem(Q name)
  this.sdTheme.setCurrentIndex(cint(if look.theme == AutoTheme: 0 else: max(0, Themes.find(look.theme)) + 1))
  let form = newQFormLayout()
  form.addRow(Q "Font", cast[ptr QWidget](this.sdFontBox))
  form.addRow(Q "Size (pt)", cast[ptr QWidget](this.sdSizeBox))
  form.addRow(Q "READ view", cast[ptr QWidget](this.sdReadView))
  form.addRow(cast[ptr QWidget](this.sdWrapHeadlines))
  form.addRow(Q "Feed list width (characters)", cast[ptr QWidget](this.sdNavCols))
  form.addRow(Q "READ pane width (%)", cast[ptr QWidget](this.sdReadPct))
  form.addRow(cast[ptr QWidget](this.sdFeedBars))
  form.addRow(cast[ptr QWidget](this.sdRankFeeds))
  form.addRow(Q "Feed search", cast[ptr QWidget](this.sdBlind))
  form.addRow(Q "Colours", cast[ptr QWidget](this.sdTheme))
  let buttons = newQHBoxLayout()
  let me = cast[ptr QObject](this)
  if this.sdSettingsFile.len > 0:
    let openFile = newQPushButton(Q "Open settings.json")
    connect(cast[ptr QObject](openFile), SIGNAL "clicked()", me, SLOT "on_open_file()")
    buttons.addWidget(cast[ptr QWidget](openFile))
  if this.sdLogCallback != nil:
    let log = newQPushButton(Q "Fetch log")
    connect(cast[ptr QObject](log), SIGNAL "clicked()", me, SLOT "on_fetch_log()")
    buttons.addWidget(cast[ptr QWidget](log))
  buttons.addStretch()
  form.addRow(cast[ptr QLayout](buttons))
  let page = newQWidget()
  page.setLayout(cast[ptr QLayout](form))
  page

proc systemTab(this: ptr SettingsDialog, autostartName: string): ptr QWidget =
  ## "Start with the session": an XDG autostart entry (the file is the truth, nothing in settings).
  ## Input:  this: the settings window; autostartName: the program's name for autostart
  ## Output: the page
  this.sdAutostart = newQCheckBox(Q "Start with the session")
  this.sdAutostart.setChecked(isAutostart(autostartName))
  let layout = newQVBoxLayout()
  layout.addWidget(cast[ptr QWidget](this.sdAutostart))
  layout.addStretch()
  let page = newQWidget()
  page.setLayout(cast[ptr QLayout](layout))
  page

proc chosenLook(this: ptr SettingsDialog, look: LookSettings): LookSettings =
  ## The settings of the tab Display as they are now.
  ## Input:  this: the settings window; look: the settings before, for what the tab does not show
  ## Output: the settings
  result = look
  let name = ($this.sdFontBox.currentText()).strip()
  if name.len > 0: result.fonts[colReading].font = name
  result.fonts[colReading].size = this.sdSizeBox.value().int
  result.readView = ReadViews[clamp(this.sdReadView.currentIndex().int, 0, ReadViews.high)]
  result.wrapHeadlines = this.sdWrapHeadlines.isChecked()
  result.navCols = this.sdNavCols.value().int
  result.readPct = this.sdReadPct.value().int
  result.feedBars = this.sdFeedBars.isChecked()
  result.rankFeeds = this.sdRankFeeds.isChecked()
  result.blindSearch = BlindSearches[clamp(this.sdBlind.currentIndex().int, 0, BlindSearches.high)]
  let themeIndex = this.sdTheme.currentIndex().int
  result.theme = if themeIndex <= 0: AutoTheme else: Themes[clamp(themeIndex - 1, 0, Themes.high)]

# ---------------------------------------------------------------- the window
proc showSettings*(owner: int, feeds: seq[FeedRow], daemon: DaemonSettings, look: LookSettings,
                   onOk: proc (r: SettingsResult), lookTab = true, displayTab = false, settingsFile = "",
                   appId = DaemonAppId, daemonInfo: seq[feedbackend.FeedInfo] = @[], onLog: proc () = nil,
                   autostartName = "") =
  ## `daemonInfo`: the daemon's per-feed state (daemon mode); its check intervals are shown next to the feeds.
  ## `onOk` gets everything when the user accepts, Cancel changes nothing. `lookTab` (reader2's Darstellung) is not
  ## offered here; `look` comes back with the Display tab's values when `displayTab`, else as given.
  ## `autostartName`: a tab System with "Start with the session" (an XDG autostart entry).
  ## Input:  owner: the main window; feeds, daemon, look: the current settings; settingsFile: opened by a button, "" = none;
  ##         appId: the program's name at the daemon; onLog: opens the fetch log, nil = no button; the others as above
  ## Output: onOk called with the new settings; the window stays open until it is closed
  discard lookTab
  if dialogOpen != nil:
    settingsDialog.raise()
    settingsDialog.activateWindow()
    return
  gAppId = appId
  gPairId = ""
  gOriginal = feeds
  let dialog = newSettingsDialog()
  setDialogParent(cast[pointer](dialog), cast[pointer](owner))   # transient for the main window: placed over it
  dialogOpen = dialog
  dialog.sdSettingsFile = settingsFile
  dialog.sdLogCallback = onLog
  dialog.setWindowTitle(Q "Settings")
  let tabs = newQTabWidget()
  discard tabs.addTab(dialog.feedsTab(feeds, daemonInfo), Q "Feeds")
  discard tabs.addTab(dialog.daemonTab(daemon), Q "FeedDaemon")
  if displayTab: discard tabs.addTab(dialog.displayTab(look), Q "Display")
  if autostartName.len > 0: discard tabs.addTab(dialog.systemTab(autostartName), Q "System")
  let buttons = newQDialogButtonBox()
  discard buttons.addButton(QDialogButtonBox_StandardButton.Ok)
  discard buttons.addButton(QDialogButtonBox_StandardButton.Cancel)
  connect(cast[ptr QObject](buttons), SIGNAL "accepted()", cast[ptr QObject](dialog), SLOT "accept()")
  connect(cast[ptr QObject](buttons), SIGNAL "rejected()", cast[ptr QObject](dialog), SLOT "reject()")
  let layout = newQVBoxLayout()
  layout.addWidget(cast[ptr QWidget](tabs))
  layout.addWidget(cast[ptr QWidget](buttons))
  dialog.setLayout(cast[ptr QLayout](layout))
  dialog.resize(760, 640)
  while true:
    if dialog.exec() != 1.cint: break                       # Cancel / closed
    let d = dialog.chosen()
    if d.setting == dsRemote and d.url.len == 0:
      dialog.say(false, "Enter the address of the external FeedDaemon (tab “FeedDaemon”).")
      tabs.setCurrentIndex(1)
      continue
    let rows = dialog.rows()
    let changed = rows != feeds
    let chosenLook = if displayTab: dialog.chosenLook(look) else: look
    if autostartName.len > 0:
      let wanted = dialog.sdAutostart.isChecked()
      if wanted != isAutostart(autostartName): setAutostart(autostartName, wanted)
    onOk(SettingsResult(feeds: rows, feedsChanged: changed, daemon: d, look: chosenLook))
    break
  gPairId = ""
  dialogOpen = nil
  dialog.deleteLater()

nimqt.insertAllSlotImplementations
