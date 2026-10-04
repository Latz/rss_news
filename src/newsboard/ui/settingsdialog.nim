## Settings window (opened by the gear icon): the everyday options -- provider, on/off, API key, model,
## interests, minimum score, clicks -- and the reader's preferred categories. Rarely used options live in
## the "Erweiterte KI-Einstellungen" window (advanceddialog.nim).
## The window works on a draft of the settings: the advanced window applies into it, and only OK here
## hands it to `onSave`; Cancel drops everything. Drawn in the glass style of the main window
## (glassdialog.nim).

import std/strutils
import winim/lean
import ../config, ../model
import ../ai/aiservice
import ./dialogkit, ./advanceddialog, ./glassdialog, ./imguilite

const
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  ClientWidth = 780'i32
  ClientHeight = 500'i32
  CardY = 48'f32
  CardHeight = 372'f32
  AiCardWidth = 474'f32      # the AI card; the category card sits to its right
  CardGap = 10'f32
  FieldX = 130'f32           # fields inside a card (card-local), labels at 14
  AiFieldWidth = AiCardWidth - FieldX - 14

var
  gDialog: GlassDialog
  gOpen: bool
  gDraft: AiSettings         # the settings being edited (initial values + what the advanced window applied)
  gKeyShown: bool            # the API key in plain text (display only, never saved)
  gSave: proc (ai: AiSettings)
  gClearClicks: proc (): int
  gRerate: proc (ai: AiSettings): int
  gGetTopics: proc (): TopicHints
  gResetTopics: proc ()
  gResetCategories: proc ()
  gCategories: seq[string]
  # the fields (text ones are fixed-size buffers, see imguilite.toBuffer)
  gProvider: int
  gEnabled, gUseClicks: bool
  gKey, gModel, gInterests, gPreferred: string
  gMinScore: int
  gStatus: string

proc mainValues(): MainValues =
  MainValues(enabled: gEnabled, useClicks: gUseClicks, apiKey: fromBuffer(gKey).strip(),
             model: fromBuffer(gModel).strip(), interests: fromBuffer(gInterests).strip(), minScore: gMinScore,
             preferredCategories: fromBuffer(gPreferred).splitLines())   # cleaned up by the caller

proc currentSettings(): AiSettings = mergeDraft(gDraft, mainValues())

proc runTest() =
  let aiSettings = currentSettings()
  if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
    gStatus = "Kein API-Key angegeben."; return
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  var probe = aiSettings
  probe.enabled = true
  probe.timeoutSec = 20
  let sample = @[AiItem(id: 1, source: "Test", title: "Neues Gesetz zur Energiewende beschlossen",
                        snippet: "Der Bundestag hat heute ein umfassendes Paket verabschiedet."),
                 AiItem(id: 2, source: "Test", title: "Lokaler Verein feiert Jubiläum", snippet: "")]
  let outcome = rateBatch(probe, sample, gCategories)
  discard SetCursor(previousCursor)
  gStatus = if outcome.ok: "Verbindung OK – Modell antwortet." else: "Fehler: " & outcome.error

proc openAdvanced() =
  showAdvancedDialog(gDialog.hwnd, currentSettings(), gKeyShown, AdvancedActions(
    onApply: proc (updated: AiSettings) =
      gDraft.baseUrl = updated.baseUrl
      gDraft.reasoning = updated.reasoning
      gProvider = providerIndexFor(gDraft.baseUrl)
      gDialog.requestFrames(),
    onShowKey: proc (plain: bool) =
      gKeyShown = plain
      gDialog.requestFrames(),
    onRerate: proc (ai: AiSettings): int =
      if gRerate.isNil: 0 else: gRerate(ai),
    onClearClicks: proc (): int =
      if gClearClicks.isNil: 0 else: gClearClicks(),
    getTopics: proc (): TopicHints =
      if gGetTopics.isNil: TopicHints() else: gGetTopics(),
    onResetTopics: proc () =
      if not gResetTopics.isNil: gResetTopics()))

proc label(text: string, y: float32) =
  cursor(14, y + 5)
  imguilite.text(text)

proc drawContents(dialog: GlassDialog) =
  # -- KI-Priorisierung (left) ------------------------------------------------------------
  if beginCard("##ai", 14, CardY, AiCardWidth, CardHeight):
    cursor(14, 12); textMuted("KI-Priorisierung")

    label("Anbieter", 42)
    cursor(FieldX, 42); itemWidth(AiFieldWidth)
    if combo("##provider", Providers, gProvider) and gProvider == 0:
      gDraft.baseUrl = DefaultBaseUrl   # "OpenAI": the official endpoint; a custom URL is set in the advanced window

    cursor(FieldX, 76); discard checkbox("KI-Bewertung aktivieren", gEnabled)

    label("API-Key", 108)
    cursor(FieldX, 108); itemWidth(AiFieldWidth); discard input("##key", gKey, password = not gKeyShown)
    cursor(FieldX, 136); help("Leer lassen für Umgebungsvariable OPENAI_API_KEY", AiFieldWidth)

    label("Modell", 162)
    cursor(FieldX, 162); discard inputCombo("##model", gModel, Models, AiFieldWidth)

    label("Interessen", 198)
    cursor(FieldX, 198); discard inputMultiline("##interests", gInterests, AiFieldWidth, 60)
    cursor(FieldX, 262); help("z. B. Energiewende, ÖPNV. Passende Meldungen werden höher bewertet.", AiFieldWidth)

    label("Mindest-Score", 302)
    cursor(FieldX, 302); itemWidth(120); discard spin("##minscore", gMinScore, 0, 10)
    cursor(FieldX + 132, 307); help("0 = alle anzeigen")

    label("Optionen", 338)
    cursor(FieldX, 338); discard checkbox("Meine Klicks berücksichtigen", gUseClicks)
  endCard()

  # -- Kategorien (right) -------------------------------------------------------------------
  let categoryX = 14 + AiCardWidth + CardGap
  let categoryWidth = ClientWidth.float32 - categoryX - 14
  let innerWidth = categoryWidth - 28
  if beginCard("##categories", categoryX, CardY, categoryWidth, CardHeight):
    cursor(14, 12); textMuted("Kategorien")
    cursor(14, 42); imguilite.text("Bevorzugte Kategorien")
    cursor(14, 64); help("eine pro Zeile", innerWidth)
    cursor(14, 88); discard inputMultiline("##preferred", gPreferred, innerWidth, 130)
    cursor(14, 226)
    help("Stehen immer vorn, die KI ordnet Meldungen bevorzugt dort ein (+1 Score). Freie Tab-Plätze " &
         "(höchstens 8) füllt die KI mit weiteren Kategorien aus den aktuellen Meldungen.", innerWidth)
    cursor(14, CardHeight - 14 - 32)
    if button("Kategorien zurücksetzen", innerWidth, 32):
      if not gResetCategories.isNil: gResetCategories()
      gStatus = "Automatische Kategorien zurückgesetzt – „Alle Meldungen neu bewerten“ baut sie neu auf."
  endCard()

  # -- status line and footer --------------------------------------------------------------------
  cursor(18, CardY + CardHeight + 8); help(gStatus, ClientWidth.float32 - 36)

  let footerY = ClientHeight.float32 - 14 - 32
  cursor(14, footerY)
  if button("Verbindung testen", 150, 32):
    if effectiveApiKey(AiSettings(apiKey: fromBuffer(gKey).strip())).len == 0:
      gStatus = "Kein API-Key angegeben."
    else:
      gStatus = "Teste …"
      dialog.runAfterFrame(runTest)   # the request blocks; show "Teste …" first
  sameLine()
  if button("Erweiterte Einstellungen…", 210, 32):
    dialog.runAfterFrame(openAdvanced)   # creating a window inside a frame would paint it re-entrantly
  cursor(ClientWidth.float32 - 14 - 90 - 8 - 84, footerY)
  if button("OK", 84, 32):
    if not gSave.isNil: gSave(currentSettings())
    dialog.requestClose()
  sameLine()
  if button("Abbrechen", 90, 32): dialog.requestClose()

proc showSettingsDialog*(owner: HWND, ai: AiSettings, categories: seq[string],
                         onSave: proc (ai: AiSettings), onRerate: proc (ai: AiSettings): int,
                         onClearClicks: proc (): int, getTopics: proc (): TopicHints,
                         onResetTopics: proc (), onResetCategories: proc ()) =
  if gOpen:
    discard SetForegroundWindow(gDialog.hwnd); return
  gOpen = true
  gSave = onSave
  gRerate = onRerate
  gClearClicks = onClearClicks
  gGetTopics = getTopics
  gResetTopics = onResetTopics
  gResetCategories = onResetCategories
  gCategories = categories
  gDraft = ai
  gKeyShown = false
  gProvider = providerIndexFor(ai.baseUrl)
  gEnabled = ai.enabled
  gUseClicks = ai.useClicks
  gKey = toBuffer(ai.apiKey)
  gModel = toBuffer(ai.model)
  gInterests = toBuffer(ai.interests)
  gPreferred = toBuffer(ai.preferredCategories.join("\n"))
  gMinScore = clamp(ai.minScore, 0, 10)
  gStatus = ""
  gDialog = openGlassDialog(owner, "Einstellungen", ClientWidth, ClientHeight, 40, false,
                            drawContents, onClosed = proc () = gOpen = false)
