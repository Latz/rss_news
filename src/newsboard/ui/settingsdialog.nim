## Settings window (opened by the gear icon). Currently only the AI section,
## and only OpenAI: on/off, API key, model, API URL, plus a connection test.
## Plain Win32 child controls on a small top-level window; OK/Übernehmen hands
## the edited AiSettings back through `onSave`.

import std/strutils
import winim/lean
import ../config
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
  IdOk      = IDOK.int
  IdCancel  = IDCANCEL.int
  Models = ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4.1", "gpt-4o"]

var
  gDlg: HWND
  gFont: HFONT
  gSave: proc (ai: AiSettings)
  gClearClicks: proc (): int            # returns how many clicks were forgotten
  gRerate: proc (ai: AiSettings): int   # saves, resets the newest ratings; returns how many
  gCategories: seq[string]
  gMaxBatch, gTimeout: int   # carried through unchanged (not editable here)

proc utf8Of(w: seq[WCHAR], len: int): string =
  if len <= 0: return ""
  let n = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr w[0]), len.int32, nil, 0, nil, nil)
  if n <= 0: return ""
  result = newString(n)
  discard WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr w[0]), len.int32,
                              cast[LPSTR](addr result[0]), n, nil, nil)

proc textOf(dlg: HWND, id: int): string =
  let ctl = GetDlgItem(dlg, id.int32)
  let len = GetWindowTextLengthW(ctl)
  var buf = newSeq[WCHAR](len + 1)
  discard GetWindowTextW(ctl, cast[LPWSTR](addr buf[0]), len + 1)
  utf8Of(buf, len).strip()

proc checked(dlg: HWND, id: int): bool =
  SendMessageW(GetDlgItem(dlg, id.int32), BM_GETCHECK, 0, 0) == BST_CHECKED

proc minScoreOf(dlg: HWND): int =
  try: parseInt(textOf(dlg, IdMinScore)) except ValueError: 0

proc collect(dlg: HWND): AiSettings =
  AiSettings(enabled: checked(dlg, IdEnable), apiKey: textOf(dlg, IdKey), model: textOf(dlg, IdModel),
             baseUrl: textOf(dlg, IdUrl), interests: textOf(dlg, IdInterests), useClicks: checked(dlg, IdUseClicks),
             reasoning: checked(dlg, IdReasoning), minScore: clamp(minScoreOf(dlg), 0, 10), maxBatch: gMaxBatch, timeoutSec: gTimeout)

proc setFont(ctl: HWND) =
  discard SendMessageW(ctl, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))

proc add(parent: HWND, cls, text: string, style: DWORD, x, y, w, h: int32, id: int = 0,
         exStyle: DWORD = 0): HWND =
  result = CreateWindowExW(exStyle, cls, text, DWORD(WS_CHILD or WS_VISIBLE) or style, x, y, w, h,
                           parent, HMENU(id), GetModuleHandleW(nil), nil)
  setFont(result)

proc runTest(dlg: HWND) =
  let ai = collect(dlg)
  let label = GetDlgItem(dlg, IdResult.int32)
  if effectiveApiKey(AiSettings(apiKey: ai.apiKey)).len == 0:
    discard SetWindowTextW(label, "Kein API-Key angegeben."); return
  discard SetWindowTextW(label, "Teste …")
  discard UpdateWindow(label)
  let old = SetCursor(LoadCursorW(HINSTANCE(0), IDC_WAIT))
  var probe = ai
  probe.enabled = true
  probe.timeoutSec = 20
  let sample = @[AiItem(id: 1, source: "Test", title: "Neues Gesetz zur Energiewende beschlossen",
                        snippet: "Der Bundestag hat heute ein umfassendes Paket verabschiedet."),
                 AiItem(id: 2, source: "Test", title: "Lokaler Verein feiert Jubiläum", snippet: "")]
  let outcome = rateBatch(probe, sample, gCategories)
  discard SetCursor(old)
  discard SetWindowTextW(label, if outcome.ok: "Verbindung OK – Modell antwortet." else: "Fehler: " & outcome.error)

proc dlgProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IdShowKey:
      let show = checked(hwnd, IdShowKey)
      discard SendMessageW(GetDlgItem(hwnd, IdKey.int32), EM_SETPASSWORDCHAR,
                           if show: 0 else: WPARAM(0x2022), 0)
      discard InvalidateRect(GetDlgItem(hwnd, IdKey.int32), nil, TRUE)
    of IdTest: runTest(hwnd)
    of IdClearClicks:
      let n = if gClearClicks.isNil: 0 else: gClearClicks()
      discard SetWindowTextW(GetDlgItem(hwnd, IdResult.int32), "Klickverlauf gelöscht (" & $n & " Einträge).")
    of IdRerate:
      let n = if gRerate.isNil: 0 else: gRerate(collect(hwnd))
      discard SetWindowTextW(GetDlgItem(hwnd, IdResult.int32),
        if n == 0: "Nichts zu bewerten (oder KI aus / kein Key)."
        else: "Neubewertung gestartet: " & $n & " Meldungen.")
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
                         onClearClicks: proc (): int) =
  if gDlg != 0:
    discard SetForegroundWindow(gDlg); return
  gSave = onSave
  gRerate = onRerate
  gClearClicks = onClearClicks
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
  let cn = +$ClassName
  wc.lpszClassName = cn
  discard RegisterClassExW(addr wc)

  const W = 500'i32
  const H = 660'i32
  var ownerRect: RECT
  discard GetWindowRect(owner, addr ownerRect)
  let x = ownerRect.left + ((ownerRect.right - ownerRect.left) - W) div 2
  let y = ownerRect.top + 40
  let dlg = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME), ClassName, "Einstellungen",
                            DWORD(WS_CAPTION or WS_SYSMENU or WS_VISIBLE), x, y, W, H,
                            owner, 0, GetModuleHandleW(nil), nil)
  gDlg = dlg

  let L = 20'i32          # left margin
  let F = 150'i32         # field x
  let FW = W - F - 36     # field width
  discard add(dlg, "BUTTON", " KI-Priorisierung ", DWORD(BS_GROUPBOX), 10, 8, W - 36, 556)
  discard add(dlg, "STATIC", "Anbieter", DWORD(SS_LEFT), L, 40, 120, 22)
  discard add(dlg, "STATIC", "OpenAI", DWORD(SS_LEFT), F, 40, FW, 22)
  let en = add(dlg, "BUTTON", "KI-Bewertung aktivieren", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), F, 68, FW, 24, IdEnable)
  discard SendMessageW(en, BM_SETCHECK, if ai.enabled: BST_CHECKED else: BST_UNCHECKED, 0)

  discard add(dlg, "STATIC", "API-Key", DWORD(SS_LEFT), L, 106, 120, 22)
  let key = add(dlg, "EDIT", ai.apiKey, DWORD(ES_AUTOHSCROLL or ES_PASSWORD or WS_TABSTOP), F, 102, FW, 26,
                IdKey, DWORD(WS_EX_CLIENTEDGE))
  discard SendMessageW(key, EM_SETPASSWORDCHAR, WPARAM(0x2022), 0)
  discard add(dlg, "BUTTON", "Key anzeigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), F, 132, 160, 22, IdShowKey)
  discard add(dlg, "STATIC", "Leer lassen, um die Umgebungsvariable OPENAI_API_KEY zu verwenden.",
              DWORD(SS_LEFT), F, 156, FW, 42)

  discard add(dlg, "STATIC", "Modell", DWORD(SS_LEFT), L, 202, 120, 22)
  let model = add(dlg, "COMBOBOX", "", DWORD(CBS_DROPDOWN or CBS_AUTOHSCROLL or WS_VSCROLL or WS_TABSTOP),
                  F, 198, FW, 200, IdModel)
  for m in Models: discard SendMessageW(model, CB_ADDSTRING, 0, cast[LPARAM](newWideCString(m)))
  discard SetWindowTextW(model, ai.model)

  discard add(dlg, "STATIC", "API-URL", DWORD(SS_LEFT), L, 240, 120, 22)
  discard add(dlg, "EDIT", ai.baseUrl, DWORD(ES_AUTOHSCROLL or WS_TABSTOP), F, 236, FW, 26, IdUrl,
              DWORD(WS_EX_CLIENTEDGE))

  discard add(dlg, "STATIC", "Interessen", DWORD(SS_LEFT), L, 278, 120, 22)
  discard add(dlg, "EDIT", ai.interests,
              DWORD(ES_MULTILINE or ES_AUTOVSCROLL or ES_WANTRETURN or WS_VSCROLL or WS_TABSTOP),
              F, 274, FW, 72, IdInterests, DWORD(WS_EX_CLIENTEDGE))
  discard add(dlg, "STATIC", "z. B. Energiewende, Netzausbau, ÖPNV. Passende Meldungen werden höher bewertet.",
              DWORD(SS_LEFT), F, 350, FW, 36)

  let uc = add(dlg, "BUTTON", "Meine Klicks berücksichtigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), F, 388, 200, 24, IdUseClicks)
  discard SendMessageW(uc, BM_SETCHECK, if ai.useClicks: BST_CHECKED else: BST_UNCHECKED, 0)
  discard add(dlg, "BUTTON", "Verlauf löschen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), F + 210, 385, 130, 28, IdClearClicks)

  let rs = add(dlg, "BUTTON", "Begründung zum Score anfordern", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP), F, 420, FW, 24, IdReasoning)
  discard SendMessageW(rs, BM_SETCHECK, if ai.reasoning: BST_CHECKED else: BST_UNCHECKED, 0)
  discard add(dlg, "STATIC", "Mindest-Score", DWORD(SS_LEFT), L, 456, 120, 22)
  discard add(dlg, "EDIT", $ai.minScore, DWORD(ES_AUTOHSCROLL or ES_NUMBER or WS_TABSTOP), F, 452, 50, 26, IdMinScore,
              DWORD(WS_EX_CLIENTEDGE))
  discard add(dlg, "STATIC", "0 = alles anzeigen; bewertete Meldungen darunter werden ausgeblendet.",
              DWORD(SS_LEFT), F + 60, 454, FW - 60, 38)

  discard add(dlg, "BUTTON", "Verbindung testen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), F, 500, 150, 28, IdTest)
  discard add(dlg, "BUTTON", "Alle neu bewerten", DWORD(BS_PUSHBUTTON or WS_TABSTOP), F + 160, 500, 160, 28, IdRerate)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), L, 536, W - 36 - 20, 22, IdResult)

  discard add(dlg, "BUTTON", "OK", DWORD(BS_DEFPUSHBUTTON or WS_TABSTOP), W - 36 - 180, H - 86, 84, 28, IdOk)
  discard add(dlg, "BUTTON", "Abbrechen", DWORD(BS_PUSHBUTTON or WS_TABSTOP), W - 36 - 90, H - 86, 90, 28, IdCancel)
