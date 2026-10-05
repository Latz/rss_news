## "Erweiterte Einstellungen", two tabs: the rarely used options (reasoning, re-rate; learned topics, history), opened from the settings window. It edits a
## copy of the settings window's draft; OK hands the reasoning option back (`onApply`), Cancel drops them.
## Nothing is saved here -- that happens with OK in the settings window. The data actions (clear the
## click history, reset the learned topics, re-rate) act at once, as they always did.
## Drawn in the glass style of the main window (glassdialog.nim).

import std/strutils
import winim/lean
import ../config, ../model
import ./dialogkit, ./glassdialog, ./imguilite, ./palette

const
  ClientWidth = 540'i32
  ClientHeight = 380'i32
  TabBarY = 50'f32
  ContentY = 88'f32          # the card under the tab bar
  CardX = 14'f32
  CardWidth = 512'f32
  FieldX = 150'f32          # fields inside a card (card-local), labels at 14
  FieldWidth = CardWidth - FieldX - 14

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

var
  gOpen: bool
  gDraft: AiSettings
  gActions: AdvancedActions
  gReasoning: bool
  gBoost, gSuppress, gStatus: string
  gOpacity, gOriginalOpacity: int
  gTheme, gOriginalTheme: int   # ord(ThemeMode)
  gCommitted: bool          # OK was pressed: opacity and colour scheme stay, otherwise the values from opening come back

proc collect(): AiSettings =
  result = gDraft
  result.reasoning = gReasoning

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: "(noch nichts gelernt)" else: topics.join(", ")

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
    cursor(14, 12); textMuted("Analyse & Verhalten")
    cursor(FieldX, 42); discard checkbox("Begründung zum Score anfordern", gReasoning)
    cursor(FieldX, 68); help("Erscheint im Hero als „Warum: …“ und kostet zusätzliche Ausgabe-Tokens.", FieldWidth)
    cursor(FieldX, 106)
    if button("Alle Meldungen neu bewerten", 240, 32):
      let count = if gActions.onRerate.isNil: 0 else: gActions.onRerate(collect())
      gStatus = if count == 0: "Nichts zu bewerten (oder KI aus / kein Key)."
                else: "Neubewertung gestartet: " & $count & " Meldungen."
    cursor(FieldX, 144); help("Übernimmt dafür die aktuellen Einstellungen und bewertet die neuesten Meldungen erneut.", FieldWidth)
  endCard()

proc drawLearnedTab() =
  # -- Gelerntes Verhalten & Historie ---------------------------------------------------------------
  if beginCard("##learned", CardX, ContentY, CardWidth, 184):
    cursor(14, 12); textMuted("Gelerntes Verhalten & Historie")
    label("Mehr davon:", 42)
    cursor(FieldX, 47); textWrapped(gBoost, FieldWidth)
    label("Weniger davon:", 92)
    cursor(FieldX, 97); textWrapped(gSuppress, FieldWidth)
    cursor(14, 138)
    if button("Klick-Verlauf löschen", 190, 32):
      let count = if gActions.onClearClicks.isNil: 0 else: gActions.onClearClicks()
      gStatus = "Klick-Verlauf gelöscht (" & $count & " Einträge)."
    sameLine()
    if button("Gelernte Themen zurücksetzen", 230, 32):
      if not gActions.onResetTopics.isNil: gActions.onResetTopics()
      showTopics()
      gStatus = "Gelernte Themen zurückgesetzt."
  endCard()

proc drawLooksTab() =
  if beginCard("##scheme", CardX, ContentY, CardWidth, 74):
    cursor(14, 12); textMuted("Farbschema")
    cursor(FieldX, 34)
    var changed = radio("Dunkel", gTheme, ord(tmDark))
    sameLine(); changed = radio("Hell", gTheme, ord(tmLight)) or changed
    sameLine(); changed = radio("Automatisch", gTheme, ord(tmAuto)) or changed
    if changed and not gActions.onTheme.isNil:
      gActions.onTheme(gTheme, false)   # live: the main window switches at once
  endCard()
  if beginCard("##looks", CardX, ContentY + 82, CardWidth, 108):
    cursor(14, 12); textMuted("Hauptfenster")
    label("Deckkraft", 40)
    cursor(FieldX, 40); itemWidth(FieldWidth)
    if slider("##opacity", gOpacity, MinWindowOpacity, 100) and not gActions.onOpacity.isNil:
      gActions.onOpacity(gOpacity, false)   # live: the main window follows while dragging
    cursor(FieldX, 70); help("Wie stark das Hauptfenster den Hintergrund durchscheinen lässt (100 % = undurchsichtig).", FieldWidth)
  endCard()

proc drawContents(dialog: GlassDialog) =
  if beginTabBar("##tabs", 16, TabBarY):
    if beginTab("Analyse"):
      drawAnalysisTab(); endTab()
    if beginTab("Gelerntes"):
      drawLearnedTab(); endTab()
    if beginTab("Darstellung"):
      drawLooksTab(); endTab()
    endTabBar()

  cursor(18, ContentY + 190 + 8); help(gStatus, ClientWidth.float32 - 36)

  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    if not gActions.onApply.isNil: gActions.onApply(collect())
    if not gActions.onOpacity.isNil: gActions.onOpacity(gOpacity, true)
    if not gActions.onTheme.isNil: gActions.onTheme(gTheme, true)
    gCommitted = true
    dialog.requestClose()
  sameLine()
  if button("Abbrechen", 90, 32): dialog.requestClose()

proc showAdvancedDialog*(owner: HWND, draft: AiSettings, keyShown: bool, actions: AdvancedActions) =
  if gOpen: return
  gOpen = true
  gDraft = draft
  gActions = actions
  gReasoning = draft.reasoning
  gStatus = ""
  gCommitted = false
  gOpacity = if actions.getOpacity.isNil: DefaultWindowOpacity else: actions.getOpacity()
  gOriginalOpacity = gOpacity
  gTheme = if actions.getTheme.isNil: ord(tmAuto) else: actions.getTheme()
  gOriginalTheme = gTheme
  showTopics()
  discard openGlassDialog(owner, "Erweiterte Einstellungen", ClientWidth, ClientHeight, 60, true,
                          drawContents, onClosed = proc () =
                            gOpen = false
                            if gCommitted: return   # cancelled / closed: back to the old look
                            if gOpacity != gOriginalOpacity and not gActions.onOpacity.isNil:
                              gActions.onOpacity(gOriginalOpacity, false)
                            if gTheme != gOriginalTheme and not gActions.onTheme.isNil:
                              gActions.onTheme(gOriginalTheme, false))
