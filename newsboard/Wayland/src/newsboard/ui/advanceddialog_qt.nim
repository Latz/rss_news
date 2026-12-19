## The advanced settings window of the Wayland version (AI details, appearance, language, learned topics; the twin of
## the GTK one). Opened from the settings window; changes to opacity / theme / language preview live and are undone on
## Cancel.

import std/strutils
import config, model, i18n
import ui/[dialogkit, themecolors]
import qtwidgets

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

proc showAdvancedDialog*(owner: Widget, draft: AiSettings, services: SettingsServices,
                        apply: proc (updated: AiSettings)) =
  if gAdvancedOpen: return
  gAdvancedOpen = true
  let window = newWindow(tr("Advanced settings"), 560, 520, owner, true)
  let content = vbox(8)
  margins(content, Pad)
  let notebook = newNotebook()
  expand(notebook, true, true)
  append(content, notebook)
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
  let rerate = newButton(tr("Re-rate all stories"))
  onClicked(rerate, proc () =
    let count = if services.onRerate.isNil: 0 else: services.onRerate(collect())
    setText(status, if count == 0: tr("Nothing to rate (or AI off / no key).")
                    else: trn("Re-rating started: {0} story.", "Re-rating started: {0} stories.", count)))
  analysis.addRow("", rerate, tr("Uses the current settings and rates the newest stories again."))
  analysis.finish()
  addPage(notebook, analysis.grid, tr("Analysis"))

  # -- Learned -------------------------------------------------------------------------------------
  var learned = newForm()
  learned.addWide(newHeading(tr("Learned behaviour & history")))
  let boost = newLabel("", wrap = true)
  let suppress = newLabel("", wrap = true)
  proc showTopics() =
    let hints = if services.getTopics.isNil: TopicHints() else: services.getTopics()
    setText(boost, topicsLine(hints.boost))
    setText(suppress, topicsLine(hints.suppress))
  showTopics()
  learned.addRow(tr("More of this:"), boost)
  learned.addRow(tr("Less of this:"), suppress)
  let clearClicks = newButton(tr("Clear click history"))
  let resetTopics = newButton(tr("Reset learned topics"))
  onClicked(clearClicks, proc () =
    let count = if services.onClearClicks.isNil: 0 else: services.onClearClicks()
    setText(status, trn("Click history cleared ({0} entry).", "Click history cleared ({0} entries).", count)))
  onClicked(resetTopics, proc () =
    if not services.onResetTopics.isNil: services.onResetTopics()
    showTopics()
    setText(status, tr("Learned topics reset.")))
  let learnedButtons = hbox(8)
  append(learnedButtons, clearClicks)
  append(learnedButtons, resetTopics)
  appendStretch(learnedButtons)
  learned.addWide(learnedButtons)
  learned.finish()
  addPage(notebook, learned.grid, tr("Learned"))

  # -- Appearance ----------------------------------------------------------------------------------
  var looks = newForm()
  looks.addWide(newHeading(tr("Colour scheme")))
  let themeDark = newRadio(tr("Dark"), originalTheme == ord(tmDark))
  let themeLight = newRadio(tr("Light"), originalTheme == ord(tmLight))
  let themeAuto = newRadio(tr("Automatic"), originalTheme == ord(tmAuto))
  radioGroup([themeDark, themeLight, themeAuto])
  let themeBox = hbox(16)
  for radio in [themeDark, themeLight, themeAuto]: append(themeBox, radio)
  appendStretch(themeBox)
  looks.addWide(themeBox)
  looks.addWide(newHelp(tr("Automatic follows the desktop: light or dark, and its accent colour.")))
  proc chosenTheme(): int =
    if isActive(themeDark): ord(tmDark) elif isActive(themeLight): ord(tmLight) else: ord(tmAuto)
  for radio in [themeDark, themeLight, themeAuto]:
    onToggled(radio, proc () =
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), false))   # live: the main window switches at once
  looks.addWide(newHeading("Sprache / Language"))
  let language = newDropDown(languageItems(), languageIndex(originalLanguage))
  looks.addWide(language)
  onSelected(language, proc () =
    if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), false)   # live
    setText(status, tr("New AI ratings appear in the new language; “Re-rate all stories” updates the existing ones.")))
  looks.addWide(newHeading(tr("Main window")))
  let opacity = newSlider(MinWindowOpacity, 100, originalOpacity)
  onValue(opacity, proc () =
    if not services.onOpacity.isNil: services.onOpacity(sliderValue(opacity), false))   # live: follows while dragging
  looks.addRow(tr("Opacity"), opacity, tr("How much of the desktop shows through the main window (100 % = opaque)."))
  looks.finish()
  addPage(notebook, looks.grid, tr("Appearance"))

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
  tuningForm.finish()
  addPage(notebook, tuningForm.grid, tr("Tuning"))

  append(content, status)
  append(content, footerBox([
    ("OK", proc () =
      apply(collect())
      if not services.onTuning.isNil:
        services.onTuning(Tuning(heroMaxAgeHours: spinValue(heroMaxAge), heroHoldHours: spinValue(heroHold),
                                 heroBreakScore: spinValue(heroBreak), heroAgePenaltyPct: spinValue(heroPenalty),
                                 subRows: spinValue(subRows), perCategory: spinValue(perCategory)))
      if not services.onOpacity.isNil: services.onOpacity(sliderValue(opacity), true)
      if not services.onTheme.isNil: services.onTheme(chosenTheme(), true)
      if not services.onLanguage.isNil: services.onLanguage(languageCode(selectedOf(language)), true)
      committed = true
      close(window)),
    (tr("Cancel"), proc () = close(window))]))
  setChild(window, content)
  # closed by Cancel / the window button: the live previews go back to the values from opening. The widgets are
  # already being deleted then, so their last values are read on every change instead.
  var lastOpacity = originalOpacity
  var lastTheme = originalTheme
  var lastLanguage = originalLanguage
  onValue(opacity, proc () = lastOpacity = sliderValue(opacity))
  for radio in [themeDark, themeLight, themeAuto]: onToggled(radio, proc () = lastTheme = chosenTheme())
  onSelected(language, proc () = lastLanguage = languageCode(selectedOf(language)))
  onDestroyed(window, proc () =
    gAdvancedOpen = false
    if committed: return
    if not services.onOpacity.isNil and lastOpacity != originalOpacity: services.onOpacity(originalOpacity, false)
    if not services.onTheme.isNil and lastTheme != originalTheme: services.onTheme(originalTheme, false)
    if not services.onLanguage.isNil and lastLanguage != originalLanguage: services.onLanguage(originalLanguage, false))
  present(window)
