## Settings window (opened by the gear icon): the everyday options -- provider, on/off, API key, model,
## interests, minimum score, clicks -- and the reader's preferred categories. Rarely used options live in
## the "Erweiterte KI-Einstellungen" window (advanceddialog.nim).
## The window works on a draft of the settings: the advanced window applies into it, and only OK here
## hands it to `onSave`; Cancel drops everything. Plain Win32 child controls (dialogkit.nim).

import std/strutils
import winim/lean
import winim/inc/commctrl
import ../config, ../model
import ../ai/aiservice
import ./dialogkit, ./advanceddialog

const
  ClassName = "NewsboardSettings"
  IdProvider = 101
  IdEnable = 102
  IdKey = 103
  IdModel = 104
  IdInterests = 105
  IdMinScore = 106
  IdMinScoreSpin = 107
  IdUseClicks = 108
  IdPreferred = 109
  IdResetCategories = 110
  IdTest = 111
  IdAdvanced = 112
  IdStatus = 113
  IdOk = IDOK.int
  IdCancel = IDCANCEL.int
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]
  ClientWidth = 780'i32
  ClientHeight = 456'i32
  PanelWidth = 474'i32      # the AI group; the category group sits to its right

var
  gDlg: HWND
  gDraft: AiSettings        # the settings being edited (initial values + what the advanced window applied)
  gKeyShown: bool           # the API key in plain text (display only, never saved)
  gSave: proc (ai: AiSettings)
  gClearClicks: proc (): int
  gRerate: proc (ai: AiSettings): int
  gGetTopics: proc (): TopicHints
  gResetTopics: proc ()
  gResetCategories: proc ()
  gCategories: seq[string]

proc minScoreOf(dlg: HWND): int =
  try: parseInt(textOf(dlg, IdMinScore)) except ValueError: 0

proc mainValues(dlg: HWND): MainValues =
  MainValues(enabled: checked(dlg, IdEnable), useClicks: checked(dlg, IdUseClicks), apiKey: textOf(dlg, IdKey),
             model: textOf(dlg, IdModel), interests: textOf(dlg, IdInterests), minScore: minScoreOf(dlg),
             preferredCategories: textOf(dlg, IdPreferred).splitLines())   # cleaned up by the caller

proc currentSettings(dlg: HWND): AiSettings = mergeDraft(gDraft, mainValues(dlg))

proc runTest(dlg: HWND) =
  let aiSettings = currentSettings(dlg)
  if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
    setText(dlg, IdStatus, "Kein API-Key angegeben."); return
  setText(dlg, IdStatus, "Teste …")
  discard UpdateWindow(GetDlgItem(dlg, IdStatus.int32))
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  var probe = aiSettings
  probe.enabled = true
  probe.timeoutSec = 20
  let sample = @[AiItem(id: 1, source: "Test", title: "Neues Gesetz zur Energiewende beschlossen",
                        snippet: "Der Bundestag hat heute ein umfassendes Paket verabschiedet."),
                 AiItem(id: 2, source: "Test", title: "Lokaler Verein feiert Jubiläum", snippet: "")]
  let outcome = rateBatch(probe, sample, gCategories)
  discard SetCursor(previousCursor)
  setText(dlg, IdStatus, if outcome.ok: "Verbindung OK – Modell antwortet." else: "Fehler: " & outcome.error)

proc openAdvanced(dlg: HWND) =
  showAdvancedDialog(dlg, currentSettings(dlg), gKeyShown, AdvancedActions(
    onApply: proc (updated: AiSettings) =
      gDraft.baseUrl = updated.baseUrl
      gDraft.reasoning = updated.reasoning
      discard SendMessageW(GetDlgItem(dlg, IdProvider.int32), CB_SETCURSEL, WPARAM(providerIndexFor(gDraft.baseUrl)), 0),
    onShowKey: proc (plain: bool) =
      gKeyShown = plain
      showKeyPlain(GetDlgItem(dlg, IdKey.int32), plain),
    onRerate: proc (ai: AiSettings): int =
      if gRerate.isNil: 0 else: gRerate(ai),
    onClearClicks: proc (): int =
      if gClearClicks.isNil: 0 else: gClearClicks(),
    getTopics: proc (): TopicHints =
      if gGetTopics.isNil: TopicHints() else: gGetTopics(),
    onResetTopics: proc () =
      if not gResetTopics.isNil: gResetTopics()))

proc dlgProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CTLCOLORSTATIC:
    result = ctlColorStatic(HDC(wParam), HWND(lParam))
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IdProvider:
      if HIWORD(wParam).int == CBN_SELCHANGE and
         SendMessageW(GetDlgItem(hwnd, IdProvider.int32), CB_GETCURSEL, 0, 0) == 0:
        gDraft.baseUrl = DefaultBaseUrl   # "OpenAI": the official endpoint; a custom URL is set in the advanced window
    of IdTest: runTest(hwnd)
    of IdAdvanced: openAdvanced(hwnd)
    of IdResetCategories:
      if not gResetCategories.isNil: gResetCategories()
      setText(hwnd, IdStatus, "Automatische Kategorien zurückgesetzt – „Alle Meldungen neu bewerten“ baut sie neu auf.")
    of IdOk:
      if not gSave.isNil: gSave(currentSettings(hwnd))
      discard DestroyWindow(hwnd)
    of IdCancel: discard DestroyWindow(hwnd)
    else: discard
    result = 0
  of WM_CLOSE:
    discard DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
    forgetHelp(hwnd)
    gDlg = 0
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showSettingsDialog*(owner: HWND, ai: AiSettings, categories: seq[string],
                         onSave: proc (ai: AiSettings), onRerate: proc (ai: AiSettings): int,
                         onClearClicks: proc (): int, getTopics: proc (): TopicHints,
                         onResetTopics: proc (), onResetCategories: proc ()) =
  if gDlg != 0:
    discard SetForegroundWindow(gDlg); return
  gSave = onSave
  gRerate = onRerate
  gClearClicks = onClearClicks
  gGetTopics = getTopics
  gResetTopics = onResetTopics
  gResetCategories = onResetCategories
  gCategories = categories
  gDraft = ai
  gKeyShown = false
  ensureFonts()
  var controls = TINITCOMMONCONTROLSEX(dwSize: DWORD(sizeof(TINITCOMMONCONTROLSEX)), dwICC: ICC_UPDOWN_CLASS)
  discard InitCommonControlsEx(addr controls)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = dlgProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  let windowClassName = +$ClassName
  wc.lpszClassName = windowClassName
  discard RegisterClassExW(addr wc)

  let style = DWORD(WS_CAPTION or WS_SYSMENU or WS_VISIBLE)
  let exStyle = DWORD(WS_EX_DLGMODALFRAME)
  let (windowWidth, windowHeight) = windowSizeFor(ClientWidth, ClientHeight, style, exStyle)
  var ownerRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  let dialogX = ownerRect.left + ((ownerRect.right - ownerRect.left) - windowWidth) div 2
  let dialogY = ownerRect.top + 40
  let dlg = CreateWindowExW(exStyle, ClassName, "Einstellungen", style, dialogX, dialogY, windowWidth, windowHeight,
                            owner, 0, GetModuleHandleW(nil), nil)
  gDlg = dlg

  # -- KI-Priorisierung (left) ------------------------------------------------------------
  let fieldWidth = PanelWidth - FieldX - 16
  discard add(dlg, "BUTTON", " KI-Priorisierung ", DWORD(BS_GROUPBOX), 10, 8, PanelWidth - 10, 364)

  discard addLabel(dlg, "Anbieter", 34)
  let provider = add(dlg, "COMBOBOX", "", DWORD(CBS_DROPDOWNLIST or WS_VSCROLL or WS_TABSTOP),
                     FieldX, 34, fieldWidth, 120, IdProvider)
  for name in Providers: addItem(provider, name)
  discard SendMessageW(provider, CB_SETCURSEL, WPARAM(providerIndexFor(ai.baseUrl)), 0)

  setChecked(add(dlg, "BUTTON", "KI-Bewertung aktivieren", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP),
                 FieldX, 68, fieldWidth, 24, IdEnable), ai.enabled)

  discard addLabel(dlg, "API-Key", 100)
  let keyField = add(dlg, "EDIT", ai.apiKey, DWORD(ES_AUTOHSCROLL or ES_PASSWORD or WS_TABSTOP),
                     FieldX, 100, fieldWidth, EditHeight, IdKey, DWORD(WS_EX_CLIENTEDGE))
  showKeyPlain(keyField, false)
  discard addHelp(dlg, "Leer lassen für Umgebungsvariable OPENAI_API_KEY", FieldX, 128, fieldWidth, 18)

  discard addLabel(dlg, "Modell", 156)
  let model = add(dlg, "COMBOBOX", "", DWORD(CBS_DROPDOWN or CBS_AUTOHSCROLL or WS_VSCROLL or WS_TABSTOP),
                  FieldX, 156, fieldWidth, 200, IdModel)
  for modelName in Models: addItem(model, modelName)
  discard SetWindowTextW(model, ai.model)

  discard addLabel(dlg, "Interessen", 194)
  discard add(dlg, "EDIT", ai.interests, DWORD(ES_MULTILINE or ES_AUTOVSCROLL or ES_WANTRETURN or WS_VSCROLL or WS_TABSTOP),
              FieldX, 194, fieldWidth, 60, IdInterests, DWORD(WS_EX_CLIENTEDGE))
  discard addHelp(dlg, "z. B. Energiewende, ÖPNV. Passende Meldungen werden höher bewertet.",
                  FieldX, 258, fieldWidth, 34)

  discard addLabel(dlg, "Mindest-Score", 298)
  let minScore = add(dlg, "EDIT", $ai.minScore, DWORD(ES_NUMBER or WS_TABSTOP), FieldX, 298, 56, EditHeight,
                     IdMinScore, DWORD(WS_EX_CLIENTEDGE))
  let spin = add(dlg, UPDOWN_CLASS, "", DWORD(UDS_SETBUDDYINT or UDS_ALIGNRIGHT or UDS_ARROWKEYS or UDS_NOTHOUSANDS),
                 0, 0, 0, 0, IdMinScoreSpin)
  discard SendMessageW(spin, UDM_SETBUDDY, WPARAM(minScore), 0)
  discard SendMessageW(spin, UDM_SETRANGE32, 0, 10)
  discard SendMessageW(spin, UDM_SETPOS32, 0, LPARAM(clamp(ai.minScore, 0, 10)))
  discard addHelp(dlg, "0 = alle anzeigen", FieldX + 66, 302, fieldWidth - 66, 18)

  discard addLabel(dlg, "Optionen", 334)
  setChecked(add(dlg, "BUTTON", "Meine Klicks berücksichtigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP),
                 FieldX, 334, fieldWidth, 24, IdUseClicks), ai.useClicks)

  # -- Kategorien (right) -------------------------------------------------------------------
  let panelX = PanelWidth + 10
  let panelWidth = ClientWidth - panelX - 10
  let innerX = panelX + 14
  let innerWidth = panelWidth - 28
  discard add(dlg, "BUTTON", " Kategorien ", DWORD(BS_GROUPBOX), panelX, 8, panelWidth, 364)
  discard add(dlg, "STATIC", "Bevorzugte Kategorien", DWORD(SS_LEFT), innerX, 34, innerWidth, 20)
  discard addHelp(dlg, "eine pro Zeile", innerX, 54, innerWidth, 18)
  let preferred = add(dlg, "EDIT", "", DWORD(ES_MULTILINE or ES_AUTOVSCROLL or ES_WANTRETURN or WS_VSCROLL or WS_TABSTOP),
                      innerX, 76, innerWidth, 130, IdPreferred, DWORD(WS_EX_CLIENTEDGE))
  discard SetWindowTextW(preferred, ai.preferredCategories.join("\r\n"))
  discard addHelp(dlg, "Stehen immer vorn, die KI ordnet Meldungen bevorzugt dort ein (+1 Score). Freie Tab-Plätze " &
                  "(höchstens 8) füllt die KI mit weiteren Kategorien aus den aktuellen Meldungen.",
                  innerX, 212, innerWidth, 104)
  discard add(dlg, "BUTTON", "Kategorien zurücksetzen", DWORD(BS_PUSHBUTTON or WS_TABSTOP),
              innerX, 326, innerWidth, ButtonHeight, IdResetCategories)

  # -- status line and footer --------------------------------------------------------------------
  discard addHelp(dlg, "", 14, 382, ClientWidth - 28, 18, IdStatus)
  let footerY = ClientHeight - 12 - ButtonHeight
  discard add(dlg, "BUTTON", "Verbindung testen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), 10, footerY, 150, ButtonHeight, IdTest)
  discard add(dlg, "BUTTON", "Erweiterte Einstellungen…", DWORD(BS_PUSHBUTTON or WS_TABSTOP), 170, footerY, 210, ButtonHeight, IdAdvanced)
  discard add(dlg, "BUTTON", "OK", DWORD(BS_DEFPUSHBUTTON or WS_TABSTOP), ClientWidth - 10 - 90 - 8 - 84, footerY, 84, ButtonHeight, IdOk)
  discard add(dlg, "BUTTON", "Abbrechen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), ClientWidth - 10 - 90, footerY, 90, ButtonHeight, IdCancel)
