## Right click on a feed name in SOURCES: a menu at the mouse (a Wayland popup, placed by the compositor next to the
## click) with Rename, Stats and the feed's pictures switch. The twin of ../../Windows/src/reader/feedmenu.nim.
from std/hashes import hash
import std/[os, strutils, times]
import nimqt
import nimqt/[qmenu, qaction, qpoint, qwidget, qdialog, qlabel, qboxlayout, qformlayout, qdialogbuttonbox, qobject]
import nimqt/tools/signals
import queries
import ../reader2/askdlg
from ../../../common/src/reader/state import activePalette

nimqt.init

const glue = currentSourcePath().parentDir / "qtglue.h"
{.emit: "/* " & glue.extractFilename & " " & $hash(staticRead(glue)) & " */".}   # a changed header changes this file: Nim recompiles it
proc setBarChart(label: ptr QLabel, counts: ptr cint, n, w, h: cint, hot, muted: cuint) {.importcpp: "rg::setBarChart(@)", header: glue.}

proc whenText(unix: int64): string =
  if unix <= 0: "-" else: fromUnix(unix).local.format("yyyy-MM-dd HH:mm")

proc owner(handle: int): ptr QWidget = cast[ptr QWidget](handle)

proc showStats*(owner: int, feedTitle: string, stats: FeedStats, hourly: seq[int]) =
  ## `hourly`: stories per hour, the last entry is the current hour (the 48 h bars of the main window's top strip).
  let rows = [("Address", stats.url),
              ("Stories", $stats.total & "  (" & $stats.unread & " unread, " & $stats.read & " read, " & $stats.starred & " starred)"),
              ("Newest story", whenText(stats.newest)),
              ("Oldest story", whenText(stats.oldest)),
              ("Last 7 days", $stats.last7 & " stories"),
              ("Last 30 days", $stats.last30 & " stories  (" & formatFloat(stats.last30 / 30, ffDecimal, 1) & " per day)"),
              ("Last fetch", whenText(stats.lastFetch)),
              ("Last error", if stats.error.len > 0: stats.error else: "none")]
  let dialog = newQDialog(owner(owner))
  dialog.setWindowTitle(Q("Stats: " & feedTitle))
  let form = newQFormLayout()
  for (label, value) in rows:
    let valueLabel = newQLabel(Q value)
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
  let buttons = newQDialogButtonBox()
  discard buttons.addButton(QDialogButtonBox_StandardButton.Close)
  connect(cast[ptr QObject](buttons), SIGNAL "rejected()", cast[ptr QObject](dialog), SLOT "reject()")
  form.addRow(cast[ptr QWidget](buttons))
  dialog.setLayout(cast[ptr QLayout](form))
  dialog.resize(520, 420)
  discard dialog.exec()
  dialog.deleteLater()

proc openFeedMenu*(owner: int, screenX, screenY: int32, feedTitle: string, stats: FeedStats, hourly: seq[int],
                   onRename: proc (newTitle: string), pictures: bool, onPictures: proc ()) =
  ## "Rename feed" asks for the new name and hands it to `onRename`; "Stats" shows `stats`; "Pictures" switches the
  ## feed's pictures in READ (`pictures`: on now) through `onPictures`. `screenX`, `screenY`: global position.
  let menu = newQMenu(owner(owner))
  discard menu.addSection(Q feedTitle)
  let rename = menu.addAction(Q "Rename feed …")
  let statsAction = menu.addAction(Q "Stats")
  let picturesAction = menu.addAction(Q(if pictures: "Pictures: on" else: "Pictures: off"))
  let chosen = menu.exec(newQPoint(screenX.cint, screenY.cint))
  menu.deleteLater()
  if chosen == rename:
    ask(owner, "Rename feed", "New name of \"" & feedTitle & "\"", "", proc (value: string): string =
      onRename(value.strip())
      "")
  elif chosen == statsAction: showStats(owner, feedTitle, stats, hourly)
  elif chosen == picturesAction: onPictures()
