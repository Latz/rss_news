## The fetch log window: the daemon's log lines (feeds checked, new articles, errors), polled every 2 s while it is
## open. The request goes through the feedlink thread (linkRequestLog); the answer arrives in fetching.collectLink ->
## logAdd. The box at the top shows only the lines that contain its text (ignoring case).
## The Qt twin of ../../Windows/src/feedmatrix/logwin.nim.
##
## Input:  the daemon's log lines with a filter for those that matter (logAdd).
## Output: the window with the lines.
import std/strutils
import nimqt
import nimqt/[qwidget, qlineedit, qplaintextedit, qboxlayout, qtimer, qobject, qfont, qevent, qscrollbar]
import nimqt/tools/signals
import feedlink, feedbackend

nimqt.init

const
  PollMs = 2000
  MaxLines = 5000   # kept lines; past this the oldest go

var
  kept: seq[string]   # the lines the user wants, before the box filters them
  lastLine: int64     # number of the newest log line received (the next request asks for the ones after it)
  openWindow: pointer # the LogWindow while it is open

inheritQObject(LogWindow, QWidget):
  var logBox: ptr QLineEdit
  var logView: ptr QPlainTextEdit
  var logPoll: ptr QTimer
  slot_defer on_poll(): linkRequestLog(lastLine)
  slot_defer on_filter(): showLines(this)
  override closeEvent(e: ptr QCloseEvent):
    # The window closes: stops asking for new lines.
    # Input:  e: the event
    # Output: openWindow = nil
    this.logPoll.stop()
    openWindow = nil
    this.deleteLater()

template logWindow(): ptr LogWindow =
  ## The open log window.
  ## Input:  none (openWindow)
  ## Output: the window, nil = closed
  cast[ptr LogWindow](openWindow)

proc useFixedFont(widget: pointer) {.importcpp: "((QWidget*)#)->setFont(QFontDatabase::systemFont(QFontDatabase::FixedFont))",
                                     header: "<QFontDatabase>".}
  ## Gives a widget the desktop's monospace font.
  ## Input:  widget: the widget (QWidget*)
  ## Output: none

proc showLines(this: ptr LogWindow) =
  ## Shows the kept lines that hold the text of the filter box, scrolled to the end.
  ## Input:  this: the log window
  ## Output: the window's text
  let needle = ($this.logBox.text()).toLowerAscii()
  var lines: seq[string]
  for line in kept:
    if needle.len == 0 or needle in line.toLowerAscii(): lines.add line
  this.logView.setPlainText(Q lines.join("\n"))
  let bar = this.logView.verticalScrollBar()
  bar.setValue(bar.maximum())

proc logAdd*(reply: LogReply, wanted: proc (line: string): bool) =
  ## New lines from the daemon that `wanted` accepts (an error replaces the title, the text stays).
  ## Input:  reply: the daemon's answer; wanted: says whether a line is kept
  ## Output: kept, lastLine, the window's text and title; nothing while it is closed
  if logWindow == nil: return
  logWindow.setWindowTitle(Q(if reply.error.len > 0: "Fetch log - " & reply.error else: "Fetch log"))
  if reply.error.len > 0: return
  lastLine = reply.last
  var added = false
  for line in reply.lines:
    if wanted(line):
      kept.add line
      added = true
  if not added: return
  if kept.len > MaxLines: kept = kept[kept.len - MaxLines .. ^1]
  showLines(logWindow)

proc openLogWindow*() =
  ## Opens the log window, or brings the open one to the front.
  ## Input:  none
  ## Output: the window, its poll timer started, the first lines asked from the daemon
  if logWindow != nil:
    logWindow.raise()
    logWindow.activateWindow()
    return
  let window = newLogWindow()
  window.setWindowTitle(Q "Fetch log")
  window.logBox = newQLineEdit()
  window.logBox.setPlaceholderText(Q "Show only lines containing …")
  window.logView = newQPlainTextEdit()
  window.logView.setReadOnly(true)
  window.logView.setLineWrapMode(QPlainTextEdit_LineWrapMode.NoWrap)
  useFixedFont(cast[pointer](window.logView))
  let layout = newQVBoxLayout()
  layout.addWidget(cast[ptr QWidget](window.logBox))
  layout.addWidget(cast[ptr QWidget](window.logView))
  window.setLayout(cast[ptr QLayout](layout))
  window.resize(1000, 600)
  connect(cast[ptr QObject](window.logBox), SIGNAL "textChanged(QString)", cast[ptr QObject](window), SLOT "on_filter()")
  window.logPoll = newQTimer(cast[ptr QObject](window))
  connect(cast[ptr QObject](window.logPoll), SIGNAL "timeout()", cast[ptr QObject](window), SLOT "on_poll()")
  window.logPoll.start(PollMs.cint)
  lastLine = 0
  kept.setLen(0)
  openWindow = window
  window.show()
  window.logBox.setFocus()
  linkRequestLog(0)

nimqt.insertAllSlotImplementations
