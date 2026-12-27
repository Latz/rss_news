## The feed's Details window (right-click menu, :stats); the menu itself is drawn by draw.drawPicker. The twin of ../../Windows/src/feedmatrix/feedmenu.nim.
##
## Input:  the owner window, a feed's title, statistics and stories per hour.
## Output: the window on the screen.
from std/hashes import hash
import std/[os, strutils, times]
import std/xmltree except `$`
import nimqt
import nimqt/[qwidget, qdialog, qlabel, qboxlayout, qformlayout, qdialogbuttonbox, qobject, qpushbutton]
import nimqt/tools/signals
from feedcore/fetcher import checkFeed
import queries/queries
from ../../../common/src/feedmatrix/state/state import activePalette

nimqt.init

const glue = currentSourcePath().parentDir / "qtglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it
proc setBarChart(label: ptr QLabel, counts: ptr cint, n, w, h: cint, hot, muted: cuint) {.importcpp: "rg::setBarChart(@)", header: glue.}
  ## Draws a bar chart into a label.
  ## Input:  label: the label; counts, n: the values; w, h: the chart's size; hot, muted: colours of the bars and of empty
  ##         hours, 0xRRGGBB
  ## Output: the label's picture

proc whenText(unix: int64): string =
  ## A time as text.
  ## Input:  unix: seconds since 1970
  ## Output: "2026-12-27 14:05" in local time, "-" for none
  if unix <= 0: "-" else: fromUnix(unix).local.format("yyyy-MM-dd HH:mm")

proc owner(handle: int): ptr QWidget =
  ## A window handle as Qt's type.
  ## Input:  handle: the QWidget* as a number
  ## Output: the pointer
  cast[ptr QWidget](handle)

proc linksAndSelection(label: ptr QLabel) {.importcpp: "#->setTextInteractionFlags(Qt::TextBrowserInteraction)", header: "<QLabel>".}
  ## A label's links can be clicked and its text selected.
  ## Input:  label: the label
  ## Output: none
proc setDialogParent(dialog, owner: pointer) {.importcpp: "((QWidget*)#)->setParent((QWidget*)#, Qt::Dialog)", header: "<QWidget>".}
  ## Makes a dialog belong to a window.
  ## Input:  dialog, owner: both QWidget*
  ## Output: none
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

const
  CheckIcon = "\xE2\x9C\x93"   # ✓
  CrossIcon = "\xE2\x9C\x97"   # ✗

proc linkHtml(url: string): string =
  ## An address as a link for a label.
  ## Input:  url: the address
  ## Output: HTML, "-" for ""
  if url.len == 0: "-" else: "<a href=\"" & xmltree.escape(url) & "\">" & xmltree.escape(url) & "</a>"

proc lastFetchText(stats: FeedStats): string =
  ## When the feed was fetched last, how it went and by whom (the feed daemon or this computer).
  ## Input:  stats: the feed's numbers
  ## Output: the text, "-" = never fetched
  if stats.lastFetch <= 0 and stats.error.len == 0: return "-"
  result = if stats.lastFetch > 0: whenText(stats.lastFetch) & "   " else: ""
  result.add(if stats.error.len > 0: CrossIcon & " " & stats.error else: CheckIcon & " OK")
  if stats.fetchedBy == "daemon": result.add "   (feed daemon)"   # who fetched: the daemon's try or the own fetcher's
  elif stats.fetchedBy == "feedmatrix": result.add "   (this computer)"

var checkUrl: string   # the feed address of the open stats window (it is modal: one at a time)

inheritQObject(StatsDialog, QDialog):
  var sdResult: ptr QLabel
  slot_defer on_check(): runCheck(this)

proc runCheck(this: ptr StatsDialog) =
  ## Fetches the feed once now (feedcore.checkFeed: answers and parses?) and shows the outcome; nothing is stored.
  ## Input:  this: the stats window
  ## Output: the outcome in sdResult
  this.sdResult.setText(Q "checking …")
  processEvents()                       # show it before the request blocks
  waitCursor()
  let outcome = checkFeed(checkUrl, 10, "FeedMatrix/0.1", "")
  normalCursor()
  let at = now().format("HH:mm:ss") & "   "
  this.sdResult.setText(Q(at & (if outcome.status == "OK": CheckIcon & " OK" & (if outcome.title.len > 0: " - " & outcome.title else: "")
                                else: CrossIcon & " " & outcome.status)))

proc showStats*(owner: int, feedTitle: string, stats: FeedStats, hourly: seq[int]) =
  ## `hourly`: stories per hour, the last entry is the current hour (the 48 h bars of the main window's top strip).
  ## Input:  owner: the main window; feedTitle: the feed's title; stats: its numbers; hourly: as above
  ## Output: the window, open until it is closed
  let rows = [("Stories", $stats.total & "  (" & $stats.unread & " unread, " & $stats.read & " read, " & $stats.starred & " starred)"),
              ("Newest story", whenText(stats.newest)),
              ("Oldest story", whenText(stats.oldest)),
              ("Last 7 days", $stats.last7 & " stories"),
              ("Last 30 days", $stats.last30 & " stories  (" & formatFloat(stats.last30 / 30, ffDecimal, 1) & " per day)"),
              ("Last fetch", lastFetchText(stats))]
  let dialog = newStatsDialog()
  setDialogParent(cast[pointer](dialog), cast[pointer](owner))   # transient for the main window: placed over it
  dialog.setWindowTitle(Q("Details: " & feedTitle))
  let form = newQFormLayout()
  for (label, url) in [("Website", stats.site), ("Feed address", stats.url)]:
    let linkLabel = newQLabel(Q linkHtml(url))
    linkLabel.setWordWrap(true)
    linkLabel.setOpenExternalLinks(true)
    linksAndSelection(linkLabel)
    form.addRow(Q label, cast[ptr QWidget](linkLabel))
  for (label, value) in rows:
    let failed = label == "Last fetch" and stats.error.len > 0   # red, as the Windows twin shows it
    let valueLabel = newQLabel(Q(if failed: "<span style=\"color:#e05050\">" & xmltree.escape(value) & "</span>" else: value))
    valueLabel.setWordWrap(true)
    valueLabel.setTextInteractionFlags(newQFlags[Qt_TextInteractionFlag](TextSelectableByMouse))
    form.addRow(Q label, cast[ptr QWidget](valueLabel))
  var counts: seq[cint]
  var tallest = 0
  for count in hourly:
    counts.add cint(count)
    tallest = max(tallest, count)
  let chart = newQLabel()
  if counts.len > 0:
    setBarChart(chart, addr counts[0], cint(counts.len), 440, 80, cuint(activePalette.hot), cuint(activePalette.dimmer))
  form.addRow(Q("Stories per hour, last " & $hourly.len & " h"), cast[ptr QWidget](newQLabel(Q("peak " & $tallest & " per hour"))))
  form.addRow(cast[ptr QWidget](chart))
  checkUrl = stats.url
  let checkRow = newQHBoxLayout()
  let checkButton = newQPushButton(Q "Check")
  dialog.sdResult = newQLabel(Q "fetches the feed once now")
  dialog.sdResult.setWordWrap(true)
  dialog.sdResult.setTextInteractionFlags(newQFlags[Qt_TextInteractionFlag](TextSelectableByMouse))
  checkRow.addWidget(cast[ptr QWidget](checkButton))
  checkRow.addWidget(cast[ptr QWidget](dialog.sdResult), 1)
  connect(cast[ptr QObject](checkButton), SIGNAL "clicked()", cast[ptr QObject](dialog), SLOT "on_check()")
  form.addRow(cast[ptr QLayout](checkRow))
  let buttons = newQDialogButtonBox()
  discard buttons.addButton(QDialogButtonBox_StandardButton.Close)
  connect(cast[ptr QObject](buttons), SIGNAL "rejected()", cast[ptr QObject](dialog), SLOT "reject()")
  form.addRow(cast[ptr QWidget](buttons))
  dialog.setLayout(cast[ptr QLayout](form))
  dialog.resize(520, 420)
  discard dialog.exec()
  dialog.deleteLater()

nimqt.insertAllSlotImplementations
