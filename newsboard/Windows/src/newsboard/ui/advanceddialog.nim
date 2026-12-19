## "Erweiterte Einstellungen", two tabs: the rarely used options (reasoning, re-rate; learned topics, history), opened from the settings window. It edits a
## copy of the settings window's draft; OK hands the reasoning option back (`onApply`), Cancel drops them.
## Nothing is saved here -- that happens with OK in the settings window. The data actions (clear the
## click history, reset the learned topics, re-rate) act at once, as they always did.
## Drawn in the glass style of the main window (glassdialog.nim).

import std/strutils
import winim/lean
import config, model, i18n
import glassui/[glassdialog, imguilite]
import ./palette

const
  ClientWidth = 540'i32
  ClientHeight = 500'i32
  TabBarY = 50'f32
  ContentY = 88'f32          # the card under the tab bar
  CardX = 14'f32
  CardWidth = 512'f32
  FieldX = 150'f32          # fields inside a card (card-local), labels at 14
  FieldWidth = CardWidth - FieldX - 14
  StatusY = ContentY + 304'f32   # below the tallest tab (appearance: colour scheme, language, main window)

type AdvancedActions* = object
  onApply*: proc (updated: AiSettings)    # OK: URL and reasoning back into the settings window's draft
  onShowKey*: proc (plain: bool)          # show the key in the settings window in plain text (display only)
  onRerate*: proc (ai: AiSettings): int   # re-rate the newest articles with these settings; returns how many
  onClearClicks*: proc (): int            # returns how many clicks were forgotten
  getTopics*: proc (): TopicHints
  onResetTopics*: proc ()
  getOpacity*: proc (): int                       # the main window's opacity in percent
  onOpacity*: proc (percent: int, save: bool)     # live preview while dragging; save = OK (kept and written to settings.json)
  getTheme*: proc (): int                         # ord(ThemeMode) of the colour scheme
  onTheme*: proc (mode: int, save: bool)          # same pattern as onOpacity
  getLanguage*: proc (): string                   # the setting: "auto" or a language code
  onLanguage*: proc (code: string, save: bool)    # same pattern as onTheme
  getTuning*: proc (): Tuning                     # hero / row settings (the AI ones travel in the AiSettings draft)
  onTuning*: proc (tuning: Tuning)                # OK: applied and saved

var
  gOpen: bool
  gDraft: AiSettings
  gActions: AdvancedActions
  gReasoning: bool
  gBoost, gSuppress, gStatus: string
  gOpacity, gOriginalOpacity: int
  gTheme, gOriginalTheme: int   # ord(ThemeMode)
  gLanguageIndex: int                 # the language drop-down: 0 = automatic, then one entry per language
  gOriginalLanguage: string           # the setting when the window opened ("auto" or a code)
  gTuning: Tuning
  gAiMaxAge, gAiBatch, gAiSnippet: int
  gCommitted: bool          # OK was pressed: opacity, colour scheme and language stay, otherwise the values from opening come back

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

proc collect(): AiSettings =
  result = gDraft
  result.reasoning = gReasoning
  result.maxAgeHours = gAiMaxAge
  result.maxBatch = gAiBatch
  result.snippetChars = gAiSnippet

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: tr("(nothing learned yet)") else: topics.join(", ")

proc showTopics() =
  let hints = if gActions.getTopics.isNil: TopicHints() else: gActions.getTopics()
  gBoost = topicsLine(hints.boost)
  gSuppress = topicsLine(hints.suppress)

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc drawAnalysisTab() =
  # -- Analyse & Verhalten ------------------------------------------------------------------------
  if beginCard("##analysis", CardX, ContentY, CardWidth, 190):
    cursor(14, 12); textMuted(tr("Analysis & behaviour"))
    cursor(FieldX, 42); discard checkbox(tr("Request a reason for each score"), gReasoning)
    cursor(FieldX, 68); help(tr("Shown with the main story as “Why: …” and costs additional output tokens."), FieldWidth)
    cursor(FieldX, 106)
    if button(tr("Re-rate all stories"), 240, 32):
      let count = if gActions.onRerate.isNil: 0 else: gActions.onRerate(collect())
      gStatus = if count == 0: tr("Nothing to rate (or AI off / no key).")
                else: trn("Re-rating started: {0} story.", "Re-rating started: {0} stories.", count)
    cursor(FieldX, 144); help(tr("Uses the current settings and rates the newest stories again."), FieldWidth)
  endCard()

proc drawLearnedTab() =
  # -- Gelerntes Verhalten & Historie ---------------------------------------------------------------
  if beginCard("##learned", CardX, ContentY, CardWidth, 184):
    cursor(14, 12); textMuted(tr("Learned behaviour & history"))
    label(tr("More of this:"), 42)
    cursor(FieldX, 47); textWrapped(gBoost, FieldWidth)
    label(tr("Less of this:"), 92)
    cursor(FieldX, 97); textWrapped(gSuppress, FieldWidth)
    cursor(14, 138)
    if button(tr("Clear click history"), 190, 32):
      let count = if gActions.onClearClicks.isNil: 0 else: gActions.onClearClicks()
      gStatus = trn("Click history cleared ({0} entry).", "Click history cleared ({0} entries).", count)
    sameLine()
    if button(tr("Reset learned topics"), 230, 32):
      if not gActions.onResetTopics.isNil: gActions.onResetTopics()
      showTopics()
      gStatus = tr("Learned topics reset.")
  endCard()

proc drawLooksTab() =
  if beginCard("##scheme", CardX, ContentY, CardWidth, 74):
    cursor(14, 12); textMuted(tr("Colour scheme"))
    cursor(FieldX, 34)
    var changed = radio(tr("Dark"), gTheme, ord(tmDark))
    sameLine(); changed = radio(tr("Light"), gTheme, ord(tmLight)) or changed
    sameLine(); changed = radio(tr("Automatic"), gTheme, ord(tmAuto)) or changed
    if changed and not gActions.onTheme.isNil:
      gActions.onTheme(gTheme, false)   # live: the main window switches at once
  endCard()
  if beginCard("##language", CardX, ContentY + 82, CardWidth, 74):
    cursor(14, 12); textMuted("Sprache / Language")
    cursor(FieldX, 34)
    itemWidth(FieldWidth)
    if combo("##languagechoice", languageItems(), gLanguageIndex) and not gActions.onLanguage.isNil:
      gActions.onLanguage(languageCode(gLanguageIndex), false)   # live: every text switches at once
      gStatus = tr("New AI ratings appear in the new language; “Re-rate all stories” updates the existing ones.")
  endCard()
  if beginCard("##looks", CardX, ContentY + 164, CardWidth, 108):
    cursor(14, 12); textMuted(tr("Main window"))
    label(tr("Opacity"), 40)
    cursor(FieldX, 40); itemWidth(FieldWidth)
    if slider("##opacity", gOpacity, MinWindowOpacity, 100) and not gActions.onOpacity.isNil:
      gActions.onOpacity(gOpacity, false)   # live: the main window follows while dragging
    cursor(FieldX, 70); help(tr("How much of the desktop shows through the main window (100 % = opaque)."), FieldWidth)
  endCard()

proc drawTuningTab() =
  if beginCard("##tuning", CardX, ContentY, CardWidth, 324):
    cursor(14, 12); textMuted(tr("Main story & rows"))
    label(tr("Main story at most (hours old)"), 38)
    cursor(FieldX + 150, 38); itemWidth(90); discard spin("##heromaxage", gTuning.heroMaxAgeHours, 1, 24 * 14)
    label(tr("Main story stays at least (hours)"), 66)
    cursor(FieldX + 150, 66); itemWidth(90); discard spin("##herohold", gTuning.heroHoldHours, 0, 24)
    label(tr("Breaking score that replaces it"), 94)
    cursor(FieldX + 150, 94); itemWidth(90); discard spin("##herobreak", gTuning.heroBreakScore, 1, 10)
    label(tr("Age penalty per hour (1/100 point)"), 122)
    cursor(FieldX + 150, 122); itemWidth(90); discard spin("##heropenalty", gTuning.heroAgePenaltyPct, 0, 100)
    label(tr("Rows below the main story"), 150)
    cursor(FieldX + 150, 150); itemWidth(90); discard spin("##subrows", gTuning.subRows, 5, 7)
    label(tr("Most headlines per category (0 = no limit)"), 178)
    cursor(FieldX + 150, 178); itemWidth(90); discard spin("##percategory", gTuning.perCategory, 0, 30)
    cursor(14, 212); textMuted(tr("AI"))
    label(tr("Do not rate stories older than (hours)"), 236)
    cursor(FieldX + 150, 236); itemWidth(90); discard spin("##aimaxage", gAiMaxAge, 0, 720)
    label(tr("Stories per request"), 264)
    cursor(FieldX + 150, 264); itemWidth(90); discard spin("##aibatch", gAiBatch, 1, 100)
    label(tr("Teaser characters per story"), 292)
    cursor(FieldX + 150, 292); itemWidth(90); discard spin("##aisnippet", gAiSnippet, 0, 800)
  endCard()

proc drawContents(dialog: GlassDialog) =
  if beginTabBar("##tabs", 16, TabBarY):
    if beginTab(tr("Analysis") & "##analysis"):   # fixed ids: the selected tab survives a language switch
      drawAnalysisTab(); endTab()
    if beginTab(tr("Learned") & "##learned"):
      drawLearnedTab(); endTab()
    if beginTab(tr("Appearance") & "##looks"):
      drawLooksTab(); endTab()
    if beginTab(tr("Tuning") & "##tuning"):
      drawTuningTab(); endTab()
    endTabBar()

  cursor(18, StatusY); help(gStatus, ClientWidth.float32 - 36)

  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    if not gActions.onApply.isNil: gActions.onApply(collect())
    if not gActions.onTuning.isNil: gActions.onTuning(gTuning)
    if not gActions.onOpacity.isNil: gActions.onOpacity(gOpacity, true)
    if not gActions.onTheme.isNil: gActions.onTheme(gTheme, true)
    if not gActions.onLanguage.isNil: gActions.onLanguage(languageCode(gLanguageIndex), true)
    gCommitted = true
    dialog.requestClose()
  sameLine()
  if button(tr("Cancel"), 90, 32): dialog.requestClose()

proc showAdvancedDialog*(owner: HWND, draft: AiSettings, keyShown: bool, actions: AdvancedActions) =
  discard keyShown
  if gOpen: return
  gOpen = true
  gDraft = draft
  gActions = actions
  gReasoning = draft.reasoning
  gAiMaxAge = draft.maxAgeHours
  gAiBatch = draft.maxBatch
  gAiSnippet = draft.snippetChars
  gTuning = if actions.getTuning.isNil: Tuning() else: actions.getTuning()
  gStatus = ""
  gCommitted = false
  gOpacity = if actions.getOpacity.isNil: DefaultWindowOpacity else: actions.getOpacity()
  gOriginalOpacity = gOpacity
  gTheme = if actions.getTheme.isNil: ord(tmAuto) else: actions.getTheme()
  gOriginalTheme = gTheme
  gOriginalLanguage = if actions.getLanguage.isNil: AutoSetting else: actions.getLanguage()
  gLanguageIndex = languageIndex(gOriginalLanguage)
  showTopics()
  discard openGlassDialog(owner, tr("Advanced settings"), ClientWidth, ClientHeight, 60, true,
                          drawContents, onClosed = proc () =
                            gOpen = false
                            if gCommitted: return   # cancelled / closed: back to the old look
                            if gOpacity != gOriginalOpacity and not gActions.onOpacity.isNil:
                              gActions.onOpacity(gOriginalOpacity, false)
                            if gTheme != gOriginalTheme and not gActions.onTheme.isNil:
                              gActions.onTheme(gOriginalTheme, false)
                            if languageCode(gLanguageIndex) != gOriginalLanguage and not gActions.onLanguage.isNil:
                              gActions.onLanguage(gOriginalLanguage, false))
