## "Erweiterte KI-Einstellungen": the rarely used options, opened from the settings window. It edits a
## copy of the settings window's draft; OK hands URL and reasoning back (`onApply`), Cancel drops them.
## Nothing is saved here -- that happens with OK in the settings window. The data actions (clear the
## click history, reset the learned topics, re-rate) act at once, as they always did.
## Drawn in the glass style of the main window (glassdialog.nim).

import std/strutils
import winim/lean
import ../config, ../model
import ./dialogkit, ./glassdialog, ./imguilite

const
  ClientWidth = 540'i32
  ClientHeight = 624'i32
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

var
  gOpen: bool
  gDraft: AiSettings
  gActions: AdvancedActions
  gUrl: string               # edit buffers (see imguilite.toBuffer)
  gReasoning, gShowKey: bool
  gBoost, gSuppress, gStatus: string

proc collect(): AiSettings =
  result = gDraft
  result.baseUrl = fromBuffer(gUrl).strip()
  if result.baseUrl.len == 0: result.baseUrl = DefaultBaseUrl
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

proc drawContents(dialog: GlassDialog) =
  # -- API & Verbindung ------------------------------------------------------------------------
  if beginCard("##api", CardX, 48, CardWidth, 112):
    cursor(14, 12); textMuted("API & Verbindung")
    label("API-URL", 42)
    cursor(FieldX, 42); itemWidth(FieldWidth); discard input("##url", gUrl)
    cursor(FieldX, 76)
    if checkbox("API-Key im Klartext anzeigen", gShowKey):
      if not gActions.onShowKey.isNil: gActions.onShowKey(gShowKey)
  endCard()

  # -- Analyse & Verhalten ------------------------------------------------------------------------
  if beginCard("##analysis", CardX, 168, CardWidth, 190):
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

  # -- Gelerntes Verhalten & Historie ---------------------------------------------------------------
  if beginCard("##learned", CardX, 366, CardWidth, 184):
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

  cursor(18, 560); help(gStatus, ClientWidth.float32 - 36)

  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32):
    if not gActions.onApply.isNil: gActions.onApply(collect())
    dialog.requestClose()
  sameLine()
  if button("Abbrechen", 90, 32): dialog.requestClose()

proc showAdvancedDialog*(owner: HWND, draft: AiSettings, keyShown: bool, actions: AdvancedActions) =
  if gOpen: return
  gOpen = true
  gDraft = draft
  gActions = actions
  gUrl = toBuffer(draft.baseUrl)
  gReasoning = draft.reasoning
  gShowKey = keyShown
  gStatus = ""
  showTopics()
  discard openGlassDialog(owner, "Erweiterte KI-Einstellungen", ClientWidth, ClientHeight, 60, true,
                          drawContents, onClosed = proc () = gOpen = false)
