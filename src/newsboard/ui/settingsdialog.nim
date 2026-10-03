## Settings window (opened by the gear icon). Currently only the AI section,
## and only OpenAI: on/off, API key, model, API URL, plus a connection test.
## Plain Win32 child controls on a small top-level window; OK/Übernehmen hands
## the edited AiSettings back through `onSave`.

import std/strutils
import winim/lean
import ../config, ../model
import ../ai/aiservice

const
  ClassName = "NewsboardSettings"
  IdEnable  = 101
  IdKey     = 102
  IdShowKey = 103
  IdModel   = 104
  IdUrl     = 105
  IdTest    = 106
  IdResult  = 107
  IdInterests = 108
  IdRerate  = 109
  IdUseClicks = 110
  IdClearClicks = 111
  IdReasoning = 112
  IdMinScore = 113
  IdTopicsBoost = 114
  IdTopicsSuppress = 115
  IdResetTopics = 116
  IdPreferred = 117
  IdResetCategories = 118
  IdOk      = IDOK.int
  IdCancel  = IDCANCEL.int
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]

var
  gDlg: HWND
  gFont: HFONT
  gSave: proc (ai: AiSettings)
  gClearClicks: proc (): int            # returns how many clicks were forgotten
  gRerate: proc (ai: AiSettings): int   # saves, resets the newest ratings; returns how many
  gGetTopics: proc (): TopicHints       # the topics learned from the reader's behaviour
  gResetTopics: proc ()                 # forgets them
  gResetCategories: proc ()             # the AI's categories start over
  gCategories: seq[string]
  gMaxBatch, gTimeout: int   # carried through unchanged (not editable here)

proc utf8Of(wide: seq[WCHAR], charCount: int): string =
  if charCount <= 0: return ""
  let byteCount = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr wide[0]), charCount.int32, nil, 0, nil, nil)
  if byteCount <= 0: return ""
  result = newString(byteCount)
  discard WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr wide[0]), charCount.int32,
                              cast[LPSTR](addr result[0]), byteCount, nil, nil)

proc textOf(dlg: HWND, id: int): string =
  let control = GetDlgItem(dlg, id.int32)
  let charCount = GetWindowTextLengthW(control)
  var buffer = newSeq[WCHAR](charCount + 1)
  discard GetWindowTextW(control, cast[LPWSTR](addr buffer[0]), charCount + 1)
  utf8Of(buffer, charCount).strip()

proc checked(dlg: HWND, id: int): bool =
  SendMessageW(GetDlgItem(dlg, id.int32), BM_GETCHECK, 0, 0) == BST_CHECKED

proc minScoreOf(dlg: HWND): int =
  try: parseInt(textOf(dlg, IdMinScore)) except ValueError: 0

proc collect(dlg: HWND): AiSettings =
  AiSettings(enabled: checked(dlg, IdEnable), apiKey: textOf(dlg, IdKey), model: textOf(dlg, IdModel),
             baseUrl: textOf(dlg, IdUrl), interests: textOf(dlg, IdInterests), useClicks: checked(dlg, IdUseClicks),
             reasoning: checked(dlg, IdReasoning), minScore: clamp(minScoreOf(dlg), 0, 10), maxBatch: gMaxBatch, timeoutSec: gTimeout,
             preferredCategories: textOf(dlg, IdPreferred).splitLines())   # cleaned up by the caller

proc setFont(control: HWND) =
  discard SendMessageW(control, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))

proc add(parent: HWND, className, text: string, style: DWORD, x, y, width, height: int32, id: int = 0,
         exStyle: DWORD = 0): HWND =
  result = CreateWindowExW(exStyle, className, text, DWORD(WS_CHILD or WS_VISIBLE) or style, x, y, width, height,
                           parent, HMENU(id), GetModuleHandleW(nil), nil)
  setFont(result)

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: "(noch nichts gelernt)" else: topics.join(", ")

proc showTopics(dlg: HWND) =
  let hints = if gGetTopics.isNil: TopicHints() else: gGetTopics()
  discard SetWindowTextW(GetDlgItem(dlg, IdTopicsBoost.int32), "Mehr davon: " & topicsLine(hints.boost))
  discard SetWindowTextW(GetDlgItem(dlg, IdTopicsSuppress.int32), "Weniger davon: " & topicsLine(hints.suppress))

proc runTest(dlg: HWND) =
  let aiSettings = collect(dlg)
  let label = GetDlgItem(dlg, IdResult.int32)
  if effectiveApiKey(AiSettings(apiKey: aiSettings.apiKey)).len == 0:
    discard SetWindowTextW(label, "Kein API-Key angegeben."); return
  discard SetWindowTextW(label, "Teste …")
  discard UpdateWindow(label)
  let previousCursor = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  var probe = aiSettings
  probe.enabled = true
  probe.timeoutSec = 20
  let sample = @[AiItem(id: 1, source: "Test", title: "Neues Gesetz zur Energiewende beschlossen",
                        snippet: "Der Bundestag hat heute ein umfassendes Paket verabschiedet."),
                 AiItem(id: 2, source: "Test", title: "Lokaler Verein feiert Jubiläum", snippet: "")]
  let outcome = rateBatch(probe, sample, gCategories)
  discard SetCursor(previousCursor)
  discard SetWindowTextW(label, if outcome.ok: "Verbindung OK – Modell antwortet." else: "Fehler: " & outcome.error)

proc dlgProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IdShowKey:
      let showKey = checked(hwnd, IdShowKey)
      discard SendMessageW(GetDlgItem(hwnd, IdKey.int32), EM_SETPASSWORDCHAR,
                           if showKey: 0 else: WPARAM(0x2022), 0)
      discard InvalidateRect(GetDlgItem(hwnd, IdKey.int32), nil, TRUE)
    of IdTest: runTest(hwnd)
    of IdClearClicks:
      let clearedCount = if gClearClicks.isNil: 0 else: gClearClicks()
      discard SetWindowTextW(GetDlgItem(hwnd, IdResult.int32), "Klickverlauf gelöscht (" & $clearedCount & " Einträge).")
    of IdRerate:
      let rerateCount = if gRerate.isNil: 0 else: gRerate(collect(hwnd))
      discard SetWindowTextW(GetDlgItem(hwnd, IdResult.int32),
        if rerateCount == 0: "Nichts zu bewerten (oder KI aus / kein Key)."
        else: "Neubewertung gestartet: " & $rerateCount & " Meldungen.")
    of IdResetCategories:
      if not gResetCategories.isNil: gResetCategories()
      discard SetWindowTextW(GetDlgItem(hwnd, IdResult.int32), "Automatische Kategorien zurückgesetzt – „Alle neu bewerten“ baut sie neu auf.")
    of IdResetTopics:
      if not gResetTopics.isNil: gResetTopics()
      showTopics(hwnd)
    of IdOk:
      if not gSave.isNil: gSave(collect(hwnd))
      discard DestroyWindow(hwnd)
    of IdCancel: discard DestroyWindow(hwnd)
    else: discard
    result = 0
  of WM_CLOSE:
    discard DestroyWindow(hwnd)
    result = 0
  of WM_DESTROY:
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
  gMaxBatch = ai.maxBatch; gTimeout = ai.timeoutSec
  if gFont == 0:
    gFont = CreateFontW(-15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, "Segoe UI")
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = dlgProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  let windowClassName = +$ClassName
  wc.lpszClassName = windowClassName
  discard RegisterClassExW(addr wc)

  const PanelWidth = 500'i32      # the AI panel; the category panel sits to its right
  const DialogWidth = 780'i32
  const DialogHeight = 780'i32
  var ownerRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  let dialogX = ownerRect.left + ((ownerRect.right - ownerRect.left) - DialogWidth) div 2
  let dialogY = ownerRect.top + 40
  let dlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), ClassName, "Einstellungen",
                            DWORD(WS_CAPTION or WS_SYSMENU or WS_VISIBLE), dialogX, dialogY, DialogWidth, DialogHeight,
                            owner, 0, GetModuleHandleW(nil), nil)
  gDlg = dlg

  let labelX = 20'i32         # left margin of the labels
  let fieldX = 150'i32
  let fieldWidth = PanelWidth - fieldX - 36
  discard add(dlg, "BUTTON", " KI-Priorisierung ", DWORD(BS_GROUPBOX), 10, 8, PanelWidth - 36, 676)
  discard add(dlg, "STATIC", "Anbieter", DWORD(SS_LEFT), labelX, 40, 120, 22)
  discard add(dlg, "STATIC", "OpenAI", DWORD(SS_LEFT), fieldX, 40, fieldWidth, 22)
  let enableCheckbox = add(dlg, "BUTTON", "KI-Bewertung aktivieren", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), fieldX, 68, fieldWidth, 24, IdEnable)
  discard SendMessageW(enableCheckbox, BM_SETCHECK, if ai.enabled: BST_CHECKED else: BST_UNCHECKED, 0)

  discard add(dlg, "STATIC", "API-Key", DWORD(SS_LEFT), labelX, 106, 120, 22)
  let keyField = add(dlg, "EDIT", ai.apiKey, DWORD(ES_AUTOHSCROLL or ES_PASSWORD or WS_TABSTOP), fieldX, 102, fieldWidth, 26,
                IdKey, DWORD(WS_EX_CLIENTEDGE))
  discard SendMessageW(keyField, EM_SETPASSWORDCHAR, WPARAM(0x2022), 0)
  discard add(dlg, "BUTTON", "Key anzeigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), fieldX, 132, 160, 22, IdShowKey)
  discard add(dlg, "STATIC", "Leer lassen, um die Umgebungsvariable OPENAI_API_KEY zu verwenden.",
              DWORD(SS_LEFT), fieldX, 156, fieldWidth, 42)

  discard add(dlg, "STATIC", "Modell", DWORD(SS_LEFT), labelX, 202, 120, 22)
  let model = add(dlg, "COMBOBOX", "", DWORD(CBS_DROPDOWN or CBS_AUTOHSCROLL or WS_VSCROLL or WS_TABSTOP),
                  fieldX, 198, fieldWidth, 200, IdModel)
  for modelName in Models: discard SendMessageW(model, CB_ADDSTRING, 0, cast[LPARAM](newWideCString(modelName)))
  discard SetWindowTextW(model, ai.model)

  discard add(dlg, "STATIC", "API-URL", DWORD(SS_LEFT), labelX, 240, 120, 22)
  discard add(dlg, "EDIT", ai.baseUrl, DWORD(ES_AUTOHSCROLL or WS_TABSTOP), fieldX, 236, fieldWidth, 26, IdUrl,
              DWORD(WS_EX_CLIENTEDGE))

  discard add(dlg, "STATIC", "Interessen", DWORD(SS_LEFT), labelX, 278, 120, 22)
  discard add(dlg, "EDIT", ai.interests,
              DWORD(ES_MULTILINE or ES_AUTOVSCROLL or ES_WANTRETURN or WS_VSCROLL or WS_TABSTOP),
              fieldX, 274, fieldWidth, 72, IdInterests, DWORD(WS_EX_CLIENTEDGE))
  discard add(dlg, "STATIC", "z. B. Energiewende, Netzausbau, ÖPNV. Passende Meldungen werden höher bewertet.",
              DWORD(SS_LEFT), fieldX, 350, fieldWidth, 36)

  let useClicksCheckbox = add(dlg, "BUTTON", "Meine Klicks berücksichtigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), fieldX, 388, 200, 24, IdUseClicks)
  discard SendMessageW(useClicksCheckbox, BM_SETCHECK, if ai.useClicks: BST_CHECKED else: BST_UNCHECKED, 0)
  discard add(dlg, "BUTTON", "Verlauf löschen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), fieldX + 210, 385, 130, 28, IdClearClicks)

  let reasoningCheckbox = add(dlg, "BUTTON", "Begründung zum Score anfordern", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), fieldX, 420, fieldWidth, 24, IdReasoning)
  discard SendMessageW(reasoningCheckbox, BM_SETCHECK, if ai.reasoning: BST_CHECKED else: BST_UNCHECKED, 0)
  discard add(dlg, "STATIC", "Mindest-Score", DWORD(SS_LEFT), labelX, 456, 120, 22)
  discard add(dlg, "EDIT", $ai.minScore, DWORD(ES_AUTOHSCROLL or ES_NUMBER or WS_TABSTOP), fieldX, 452, 50, 26, IdMinScore,
              DWORD(WS_EX_CLIENTEDGE))
  discard add(dlg, "STATIC", "0 = alles anzeigen; bewertete Meldungen darunter werden ausgeblendet.",
              DWORD(SS_LEFT), fieldX + 60, 454, fieldWidth - 60, 38)

  discard add(dlg, "BUTTON", "Verbindung testen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), fieldX, 500, 150, 28, IdTest)
  discard add(dlg, "BUTTON", "Alle neu bewerten", DWORD(BS_PUSHBUTTON or WS_TABSTOP), fieldX + 160, 500, 160, 28, IdRerate)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), labelX, 536, PanelWidth - 36 - 20, 22, IdResult)

  discard add(dlg, "STATIC", "Gelernte Themen", DWORD(SS_LEFT), labelX, 574, 120, 22)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), fieldX, 574, fieldWidth, 40, IdTopicsBoost)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), fieldX, 618, fieldWidth, 40, IdTopicsSuppress)
  discard add(dlg, "BUTTON", "Themen zurücksetzen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), fieldX, 662, 150, 28, IdResetTopics)
  showTopics(dlg)

  # right panel: the reader's preferred categories (the AI adds more, up to the free tab places)
  let panelX = PanelWidth - 14
  discard add(dlg, "BUTTON", " Kategorien ", DWORD(BS_GROUPBOX), panelX, 8, DialogWidth - panelX - 22, 676)
  discard add(dlg, "STATIC", "Bevorzugt (eine pro Zeile):", DWORD(SS_LEFT), panelX + 14, 40, 240, 22)
  let preferred = add(dlg, "EDIT", "", DWORD(ES_MULTILINE or ES_AUTOVSCROLL or ES_WANTRETURN or WS_VSCROLL or WS_TABSTOP),
                      panelX + 14, 66, 240, 150, IdPreferred, DWORD(WS_EX_CLIENTEDGE))
  discard SetWindowTextW(preferred, ai.preferredCategories.join("\r\n"))
  discard add(dlg, "STATIC", "Diese Kategorien stehen immer vorn, die KI ordnet Meldungen bevorzugt dort ein (+1 Score). " &
              "Freie Tab-Plätze (höchstens 8) füllt die KI automatisch mit weiteren Kategorien aus den aktuellen Meldungen.",
              DWORD(SS_LEFT), panelX + 14, 224, 240, 170)
  discard add(dlg, "BUTTON", "Kategorien zurücksetzen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), panelX + 14, 404, 200, 28, IdResetCategories)

  discard add(dlg, "BUTTON", "OK", DWORD(BS_DEFPUSHBUTTON or WS_TABSTOP), DialogWidth - 36 - 180, DialogHeight - 86, 84, 28, IdOk)
  discard add(dlg, "BUTTON", "Abbrechen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), DialogWidth - 36 - 90, DialogHeight - 86, 90, 28, IdCancel)
