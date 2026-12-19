## The advanced settings window of the Linux version (AI details, appearance, language, learned topics). Opened from
## the settings window; changes to opacity / theme / language preview live and are undone on Cancel.

import std/strutils
import gtk4
import config, model, i18n
import ui/[dialogkit, themecolors]
import ./gtkwidgets

# ---------------------------------------------------------------- advanced settings

type
  AdvancedResult = object
    ## What the advanced window hands back into the settings window's draft.
    reasoning: bool
    maxAgeHours, maxBatch, snippetChars: int

var gAdvancedOpen: bool

proc languageItems(): seq[string] =
  result.add(tr("Automatic"))
  for choice in languageChoices(): result.add(choice.name)

proc languageCode(index: int): string =
  let choices = languageChoices()
  if index <= 0 or index > choices.len: AutoSetting else: choices[index - 1].code

proc languageIndex(code: string): int =
  for index, choice in languageChoices():
    if cmpIgnoreCase(choice.code, code) == 0: return index + 1
  0

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: tr("(nothing learned yet)") else: topics.join(", ")

proc showAdvancedDialog*(owner: pointer, draft: AiSettings, services: SettingsServices,
                        apply: proc (updated: AiSettings)) =
  if gAdvancedOpen: return
  gAdvancedOpen = true
  let window = newWindow(tr("Advanced settings"), 560, 520, owner, true)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = gtk_notebook_new()
  gtk_widget_set_vexpand(notebook, TrueC)
  gtk_box_append(content, notebook)
  let status = newHelp("")

  let originalOpacity = if services.getOpacity.isNil: DefaultWindowOpacity else: services.getOpacity()
  let originalTheme = if services.getTheme.isNil: ord(tmAuto) else: services.getTheme()
  let originalLanguage = if services.getLanguage.isNil: AutoSetting else: services.getLanguage()
  var committed = false

  # -- Analysis ------------------------------------------------------------------------------------
  var analysis = newForm()
  analysis.addWide(newHeading(tr("Analysis & behaviour")))
  let reasoning = newCheck(tr("Request a reason for each score"), draft.reasoning)
  analysis.addRow("", reasoning, tr("Shown with the main story as “Why: …” and costs additional output tokens."))
  let maxAge = newSpin(0, 720, draft.maxAgeHours)
  let batch = newSpin(1, 100, draft.maxBatch)
  let snippet = newSpin(0, 800, draft.snippetChars)
  proc collect(): AiSettings =
    result = draft
    result.reasoning = isActive(reasoning)
    result.maxAgeHours = spinValue(maxAge)
    result.maxBatch = spinValue(batch)
    result.snippetChars = spinValue(snippet)
  let rerate = gtk_button_new_with_label(tr("Re-rate all stories").cstring)
  gtk_widget_set_halign(rerate, GtkAlignStart)
  onClicked(rerate, proc () =
    let count = if services.onRerate.isNil: 0 else: services.onRerate(collect())
    gtk_label_set_text(status, (if count == 0: tr("Nothing to rate (or AI off / no key).")
                                else: trn("Re-rating started: {0} story.", "Re-rating started: {0} stories.", count)).cstring))
  analysis.addRow("", rerate, tr("Uses the current settings and rates the newest stories again."))
  discard gtk_notebook_append_page(notebook, analysis.grid, gtk_label_new(tr("Analysis").cstring))

  # -- Learned -------------------------------------------------------------------------------------
  var learned = newForm()
  learned.addWide(newHeading(tr("Learned behaviour & history")))
  let boost = newLabel("", wrap = true)
  let suppress = newLabel("", wrap = true)
  proc showTopics() =
    let hints = if services.getTopics.isNil: TopicHints() else: services.getTopics()
    gtk_label_set_text(boost, topicsLine(hints.boost).cstring)
    gtk_label_set_text(suppress, topicsLine(hints.suppress).cstring)
  showTopics()
  learned.addRow(tr("More of this:"), boost)
  learned.addRow(tr("Less of this:"), suppress)
  let clearClicks = gtk_button_new_with_label(tr("Clear click history").cstring)
  let resetTopics = gtk_button_new_with_label(tr("Reset learned topics").cstring)
  onClicked(clearClicks, proc () =
    let count = if services.onClearClicks.isNil: 0 else: services.onClearClicks()
    gtk_label_set_text(status, trn("Click history cleared ({0} entry).", "Click history cleared ({0} entries).", count).cstring))
  onClicked(resetTopics, proc () =
    if not services.onResetTopics.isNil: services.onResetTopics()
    showTopics()
    gtk_label_set_text(status, tr("Learned topics reset.").cstring))
  let learnedButtons = hbox(8)
  gtk_box_append(learnedButtons, clearClicks)
  gtk_box_append(learnedButtons, resetTopics)
  learned.addWide(learnedButtons)
  discard gtk_notebook_append_page(notebook, learned.grid, gtk_label_new(tr("Learned").cstring))

  # -- Appearance ----------------------------------------------------------------------------------
  var looks = newForm()
  looks.addWide(newHeading(tr("Colour scheme")))
  let themeDark = newCheck(tr("Dark"), originalTheme == ord(tmDark))
  let themeLight = newCheck(tr("Light"), originalTheme == ord(tmLight))
  let themeAuto = newCheck(tr("Automatic"), originalTheme == ord(tmAuto))
  gtk_check_button_set_group(themeLight, themeDark)
  gtk_check_button_set_group(themeAuto, themeDark)
  let themeBox = hbox(16)
  for radio in [themeDark, themeLight, themeAuto]: gtk_box_append(themeBox, radio)
  looks.addWide(themeBox)
  proc chosenTheme(): int =
    if isActive(themeDark): ord(tmDark) elif isActive(themeLight): ord(tmLight) else: ord(tmAuto)
  for radio in [themeDark, themeLight, themeAuto]:
    onToggled(radio, proc () =
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), false))   # live: the main window switches at once
  looks.addWide(newHeading("Sprache / Language"))
  let language = newDropDown(languageItems(), languageIndex(originalLanguage))
  looks.addWide(language)
  discard g_signal_connect_data(language, "notify::selected", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), false)   # live: every text switches at once
    gtk_label_set_text(status, tr("New AI ratings appear in the new language; “Re-rate all stories” updates the existing ones.").cstring)
  looks.addWide(newHeading(tr("Main window")))
  let opacity = gtk_scale_new_with_range(GtkOrientationHorizontal, MinWindowOpacity.cdouble, 100, 1)
  gtk_range_set_value(opacity, originalOpacity.cdouble)
  gtk_widget_set_hexpand(opacity, TrueC)
  discard g_signal_connect_data(opacity, "value-changed", cast[pointer](actionCallback), cast[pointer](gActions.len), nil, 0)
  gActions.add proc () =
    if not services.onOpacity.isNil: services.onOpacity(gtk_range_get_value(opacity).int, false)   # live: follows while dragging
  looks.addRow(tr("Opacity"), opacity, tr("How much of the desktop shows through the main window (100 % = opaque)."))
  discard gtk_notebook_append_page(notebook, looks.grid, gtk_label_new(tr("Appearance").cstring))

  # -- Tuning --------------------------------------------------------------------------------------
  var tuningForm = newForm()
  let tuning = if services.getTuning.isNil: Tuning() else: services.getTuning()
  tuningForm.addWide(newHeading(tr("Main story & rows")))
  let heroMaxAge = newSpin(1, 24 * 14, tuning.heroMaxAgeHours)
  let heroHold = newSpin(0, 24, tuning.heroHoldHours)
  let heroBreak = newSpin(1, 10, tuning.heroBreakScore)
  let heroPenalty = newSpin(0, 100, tuning.heroAgePenaltyPct)
  let subRows = newSpin(5, 7, tuning.subRows)
  let perCategory = newSpin(0, 30, tuning.perCategory)
  tuningForm.addRow(tr("Main story at most (hours old)"), heroMaxAge)
  tuningForm.addRow(tr("Main story stays at least (hours)"), heroHold)
  tuningForm.addRow(tr("Breaking score that replaces it"), heroBreak)
  tuningForm.addRow(tr("Age penalty per hour (1/100 point)"), heroPenalty)
  tuningForm.addRow(tr("Rows below the main story"), subRows)
  tuningForm.addRow(tr("Most headlines per category (0 = no limit)"), perCategory)
  tuningForm.addWide(newHeading(tr("AI")))
  tuningForm.addRow(tr("Do not rate stories older than (hours)"), maxAge)
  tuningForm.addRow(tr("Stories per request"), batch)
  tuningForm.addRow(tr("Teaser characters per story"), snippet)
  discard gtk_notebook_append_page(notebook, tuningForm.grid, gtk_label_new(tr("Tuning").cstring))

  gtk_box_append(content, status)
  gtk_box_append(content, footerBox([
    ("OK", proc () =
      apply(collect())
      if not services.onTuning.isNil:
        services.onTuning(Tuning(heroMaxAgeHours: spinValue(heroMaxAge), heroHoldHours: spinValue(heroHold),
                                 heroBreakScore: spinValue(heroBreak), heroAgePenaltyPct: spinValue(heroPenalty),
                                 subRows: spinValue(subRows), perCategory: spinValue(perCategory)))
      if not services.onOpacity.isNil: services.onOpacity(gtk_range_get_value(opacity).int, true)
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), true)
      if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), true)
      committed = true
      gtk_window_destroy(window)),
    (tr("Cancel"), proc () = gtk_window_destroy(window))]))
  gtk_window_set_child(window, content)
  # closed by Cancel / the window button: the live previews go back to the values from opening
  gActions.add proc () =
    gAdvancedOpen = false
    if committed: return
    if not services.onOpacity.isNil and gtk_range_get_value(opacity).int != originalOpacity: services.onOpacity(originalOpacity, false)
    if not services.onTheme.isNil and chosenTheme() != originalTheme: services.onTheme(originalTheme, false)
    if not services.onLanguage.isNil and languageCode(selectedOf(language)) != originalLanguage:
      services.onLanguage(originalLanguage, false)
  discard g_signal_connect_data(window, "destroy", cast[pointer](actionCallback), cast[pointer](gActions.high), nil, 0)
  gtk_window_present(window)
