## Settings dialog with live-apply: every field's change signal is wired to
## the same slot, which rebuilds a Config from the current field values and
## hands it to the caller's onSave immediately -- so changes reach the
## running ticker window as you type/adjust rather than waiting for OK.
## Cancel reverts by calling onSave with the original (pre-edit) cfg.

import std/strutils
import nimqt
import nimqt/[qdialog, qformlayout, qplaintextedit, qspinbox, qlineedit,
              qcheckbox, qcombobox, qdialogbuttonbox, qwidget, qobject]
import nimqt/tools/signals
import ./config

nimqt.init

inheritQObject(SettingsDialog, QDialog):
  var feeds: ptr QPlainTextEdit
  var refreshInterval: ptr QSpinBox
  var scrollSpeed: ptr QSpinBox
  var feedTimeout: ptr QSpinBox
  var maxItemsPerFeed: ptr QSpinBox
  var oldAfterDays: ptr QSpinBox
  var oldAfterHours: ptr QSpinBox
  var removeOldItems: ptr QCheckBox
  var ageBasis: ptr QComboBox # index 0 = "added", index 1 = "published"
  var fontFamily: ptr QLineEdit
  var fontSize: ptr QSpinBox
  var tickerWidth: ptr QSpinBox
  var opacity: ptr QDoubleSpinBox
  var clickThrough: ptr QCheckBox
  var onApply: proc(newCfg: Config) {.closure.}

  # One slot every field's change signal connects to, so edits reach the
  # running ticker window immediately instead of waiting for OK.
  slot_defer on_field_changed(): applyLive(this)

proc buildConfig(this: ptr SettingsDialog): Config =
  ## Reads every widget's current value into a fresh Config.
  result.feeds = @[]
  for line in ($this.feeds.toPlainText()).splitLines():
    if line.strip().len > 0:
      result.feeds.add(line.strip())
  result.refreshIntervalMinutes = this.refreshInterval.value().int
  result.scrollSpeedPxPerSec = this.scrollSpeed.value().int
  result.feedTimeoutSec = this.feedTimeout.value().int
  result.maxItemsPerFeed = this.maxItemsPerFeed.value().int
  result.oldAfterDays = this.oldAfterDays.value().int
  result.oldAfterHours = this.oldAfterHours.value().int
  result.removeOldItems = this.removeOldItems.isChecked()
  result.ageBasis = if this.ageBasis.currentIndex() == 0: "added" else: "published"
  result.fontFamily = $this.fontFamily.text()
  result.fontPointSize = this.fontSize.value().int
  result.tickerWidth = this.tickerWidth.value().int
  result.windowOpacity = this.opacity.value().float
  result.clickThrough = this.clickThrough.isChecked()

proc applyLive(this: ptr SettingsDialog) =
  ## Called by on_field_changed on every edit; pushes the current form
  ## state straight to the caller.
  let callback = this.onApply
  if not callback.isNil:
    callback(this.buildConfig())

proc showSettingsDialog*(cfg: Config, onSave: proc(newCfg: Config) {.closure.}) =
  let dlg = newSettingsDialog()
  dlg.setWindowTitle(Q "DesktopTicker Settings")
  dlg.onApply = onSave

  dlg.feeds = newQPlainTextEdit(Q(cfg.feeds.join("\n")))
  dlg.feeds.setPlaceholderText(Q "One feed URL per line")

  dlg.refreshInterval = newQSpinBox()
  dlg.refreshInterval.setRange(1.cint, 1440.cint)
  dlg.refreshInterval.setValue(cfg.refreshIntervalMinutes.cint)

  dlg.scrollSpeed = newQSpinBox()
  dlg.scrollSpeed.setRange(10.cint, 500.cint)
  dlg.scrollSpeed.setValue(cfg.scrollSpeedPxPerSec.cint)

  dlg.feedTimeout = newQSpinBox()
  dlg.feedTimeout.setRange(1.cint, 120.cint)
  dlg.feedTimeout.setValue(cfg.feedTimeoutSec.cint)

  dlg.maxItemsPerFeed = newQSpinBox()
  dlg.maxItemsPerFeed.setRange(1.cint, 200.cint)
  dlg.maxItemsPerFeed.setValue(cfg.maxItemsPerFeed.cint)

  dlg.oldAfterDays = newQSpinBox()
  dlg.oldAfterDays.setRange(0.cint, 365.cint)
  dlg.oldAfterDays.setValue(cfg.oldAfterDays.cint)

  dlg.oldAfterHours = newQSpinBox()
  dlg.oldAfterHours.setRange(0.cint, 23.cint)
  dlg.oldAfterHours.setValue(cfg.oldAfterHours.cint)

  dlg.removeOldItems = newQCheckBox(Q "Remove old items instead of dimming them")
  dlg.removeOldItems.setChecked(cfg.removeOldItems)

  dlg.ageBasis = newQComboBox()
  dlg.ageBasis.addItem(Q "Date added to ticker")
  dlg.ageBasis.addItem(Q "Date published")
  dlg.ageBasis.setCurrentIndex(if cfg.ageBasis == "added": 0.cint else: 1.cint)

  dlg.fontFamily = newQLineEdit(Q(cfg.fontFamily))
  dlg.fontFamily.setPlaceholderText(Q "(system default)")

  dlg.fontSize = newQSpinBox()
  dlg.fontSize.setRange(6.cint, 72.cint)
  dlg.fontSize.setValue(cfg.fontPointSize.cint)

  dlg.tickerWidth = newQSpinBox()
  dlg.tickerWidth.setRange(220.cint, 3000.cint)
  dlg.tickerWidth.setValue(cfg.tickerWidth.cint)

  dlg.opacity = newQDoubleSpinBox()
  dlg.opacity.setRange(0.1, 1.0)
  dlg.opacity.setSingleStep(0.05)
  dlg.opacity.setDecimals(2.cint)
  dlg.opacity.setValue(cfg.windowOpacity.cdouble)

  dlg.clickThrough = newQCheckBox(Q "Click-through (mouse events pass to the desktop below)")
  dlg.clickThrough.setChecked(cfg.clickThrough)

  let form = newQFormLayout()
  form.addRow(Q "Feed URLs:", cast[ptr QWidget](dlg.feeds))
  form.addRow(Q "Refresh interval (min):", cast[ptr QWidget](dlg.refreshInterval))
  form.addRow(Q "Scroll speed (px/s):", cast[ptr QWidget](dlg.scrollSpeed))
  form.addRow(Q "Feed timeout (s):", cast[ptr QWidget](dlg.feedTimeout))
  form.addRow(Q "Items per feed:", cast[ptr QWidget](dlg.maxItemsPerFeed))
  form.addRow(Q "Mark item as old after (days):", cast[ptr QWidget](dlg.oldAfterDays))
  form.addRow(Q "Mark item as old after (hours):", cast[ptr QWidget](dlg.oldAfterHours))
  form.addRow(cast[ptr QWidget](dlg.removeOldItems))
  form.addRow(Q "Base age on:", cast[ptr QWidget](dlg.ageBasis))
  form.addRow(Q "Font family:", cast[ptr QWidget](dlg.fontFamily))
  form.addRow(Q "Font size:", cast[ptr QWidget](dlg.fontSize))
  form.addRow(Q "Ticker width (px):", cast[ptr QWidget](dlg.tickerWidth))
  form.addRow(Q "Window opacity:", cast[ptr QWidget](dlg.opacity))
  form.addRow(cast[ptr QWidget](dlg.clickThrough))

  let buttons = newQDialogButtonBox()
  discard buttons.addButton(QDialogButtonBox_StandardButton.Ok)
  discard buttons.addButton(QDialogButtonBox_StandardButton.Cancel)
  form.addRow(cast[ptr QWidget](buttons))

  connect(cast[ptr QObject](buttons), SIGNAL "accepted()", cast[ptr QObject](dlg), SLOT "accept()")
  connect(cast[ptr QObject](buttons), SIGNAL "rejected()", cast[ptr QObject](dlg), SLOT "reject()")

  dlg.setLayout(cast[ptr QLayout](form))

  # Every field's own change signal (valueChanged/textChanged/toggled,
  # whichever that widget type emits) connects to the one on_field_changed
  # slot declared on SettingsDialog above, which calls applyLive().
  let dlgObj = cast[ptr QObject](dlg)
  connect(cast[ptr QObject](dlg.feeds), SIGNAL "textChanged()", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.refreshInterval), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.scrollSpeed), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.feedTimeout), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.maxItemsPerFeed), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.oldAfterDays), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.oldAfterHours), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.removeOldItems), SIGNAL "toggled(bool)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.ageBasis), SIGNAL "currentIndexChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.fontFamily), SIGNAL "textChanged(QString)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.fontSize), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.tickerWidth), SIGNAL "valueChanged(int)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.opacity), SIGNAL "valueChanged(double)", dlgObj, SLOT "on_field_changed()")
  connect(cast[ptr QObject](dlg.clickThrough), SIGNAL "toggled(bool)", dlgObj, SLOT "on_field_changed()")

  if dlg.exec() != 1.cint: # QDialog::Rejected -- revert whatever was live-previewed
    onSave(cfg)

nimqt.insertAllSlotImplementations
