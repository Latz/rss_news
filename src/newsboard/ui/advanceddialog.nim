## "Erweiterte KI-Einstellungen": the rarely used options, opened from the settings window. It edits a
## copy of the settings window's draft; OK hands URL and reasoning back (`onApply`), Cancel drops them.
## Nothing is saved here -- that happens with OK in the settings window. The data actions (clear the
## click history, reset the learned topics, re-rate) act at once, as they always did.

import std/strutils
import winim/lean
import ../config, ../model
import ./dialogkit

const
  ClassName = "NewsboardAdvancedSettings"
  IdUrl = 201
  IdShowKey = 202
  IdReasoning = 203
  IdRerate = 204
  IdBoost = 205
  IdSuppress = 206
  IdClearClicks = 207
  IdResetTopics = 208
  IdStatus = 209
  IdOk = IDOK.int
  IdCancel = IDCANCEL.int
  ClientWidth = 540'i32
  ClientHeight = 520'i32

type AdvancedActions* = object
  onApply*: proc (updated: AiSettings)    # OK: URL and reasoning back into the settings window's draft
  onShowKey*: proc (plain: bool)          # show the key in the settings window in plain text (display only)
  onRerate*: proc (ai: AiSettings): int   # re-rate the newest articles with these settings; returns how many
  onClearClicks*: proc (): int            # returns how many clicks were forgotten
  getTopics*: proc (): TopicHints
  onResetTopics*: proc ()

var
  gAdvanced: HWND
  gOwner: HWND
  gDraft: AiSettings
  gActions: AdvancedActions

proc collect(dlg: HWND): AiSettings =
  result = gDraft
  result.baseUrl = textOf(dlg, IdUrl)
  if result.baseUrl.len == 0: result.baseUrl = DefaultBaseUrl
  result.reasoning = checked(dlg, IdReasoning)

proc topicsLine(topics: seq[string]): string =
  if topics.len == 0: "(noch nichts gelernt)" else: topics.join(", ")

proc showTopics(dlg: HWND) =
  let hints = if gActions.getTopics.isNil: TopicHints() else: gActions.getTopics()
  setText(dlg, IdBoost, topicsLine(hints.boost))
  setText(dlg, IdSuppress, topicsLine(hints.suppress))

proc close(dlg: HWND) =
  discard EnableWindow(gOwner, TRUE)   # the settings window was blocked while this one was open
  discard DestroyWindow(dlg)
  discard SetForegroundWindow(gOwner)

proc advancedProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_CTLCOLORSTATIC:
    result = ctlColorStatic(HDC(wParam), HWND(lParam))
  of WM_COMMAND:
    case LOWORD(wParam).int
    of IdShowKey:
      if not gActions.onShowKey.isNil: gActions.onShowKey(checked(hwnd, IdShowKey))
    of IdRerate:
      let count = if gActions.onRerate.isNil: 0 else: gActions.onRerate(collect(hwnd))
      setText(hwnd, IdStatus, if count == 0: "Nichts zu bewerten (oder KI aus / kein Key)."
                              else: "Neubewertung gestartet: " & $count & " Meldungen.")
    of IdClearClicks:
      let count = if gActions.onClearClicks.isNil: 0 else: gActions.onClearClicks()
      setText(hwnd, IdStatus, "Klick-Verlauf gelöscht (" & $count & " Einträge).")
    of IdResetTopics:
      if not gActions.onResetTopics.isNil: gActions.onResetTopics()
      showTopics(hwnd)
      setText(hwnd, IdStatus, "Gelernte Themen zurückgesetzt.")
    of IdOk:
      if not gActions.onApply.isNil: gActions.onApply(collect(hwnd))
      close(hwnd)
    of IdCancel:
      close(hwnd)
    else: discard
    result = 0
  of WM_CLOSE:
    close(hwnd)
    result = 0
  of WM_DESTROY:
    forgetHelp(hwnd)
    gAdvanced = 0
    result = 0
  else:
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc showAdvancedDialog*(owner: HWND, draft: AiSettings, keyShown: bool, actions: AdvancedActions) =
  if gAdvanced != 0:
    discard SetForegroundWindow(gAdvanced); return
  gOwner = owner
  gDraft = draft
  gActions = actions
  ensureFonts()
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = advancedProc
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
  let x = ownerRect.left + ((ownerRect.right - ownerRect.left) - windowWidth) div 2
  let y = ownerRect.top + 60
  let dlg = CreateWindowExW(exStyle, ClassName, "Erweiterte KI-Einstellungen", style, x, y, windowWidth, windowHeight,
                            owner, 0, GetModuleHandleW(nil), nil)
  gAdvanced = dlg
  discard EnableWindow(owner, FALSE)   # like a modal dialog: finish here first

  let groupWidth = ClientWidth - 20
  let fieldWidth = ClientWidth - FieldX - 30

  # API & Verbindung
  discard add(dlg, "BUTTON", " API && Verbindung ", DWORD(BS_GROUPBOX), 10, 8, groupWidth, 104)
  discard addLabel(dlg, "API-URL", 34)
  discard add(dlg, "EDIT", draft.baseUrl, DWORD(ES_AUTOHSCROLL or WS_TABSTOP), FieldX, 34, fieldWidth, EditHeight,
              IdUrl, DWORD(WS_EX_CLIENTEDGE))
  let showKey = add(dlg, "BUTTON", "API-Key im Klartext anzeigen", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP),
                    FieldX, 72, fieldWidth, 24, IdShowKey)
  setChecked(showKey, keyShown)

  # Analyse & Verhalten
  discard add(dlg, "BUTTON", " Analyse && Verhalten ", DWORD(BS_GROUPBOX), 10, 122, groupWidth, 166)
  let reasoning = add(dlg, "BUTTON", "Begründung zum Score anfordern", DWORD(BS_AUTOCHECKBOX or WS_TABSTOP),
                      FieldX, 148, fieldWidth, 24, IdReasoning)
  setChecked(reasoning, draft.reasoning)
  discard addHelp(dlg, "Erscheint im Hero als „Warum: …“ und kostet zusätzliche Ausgabe-Tokens.",
                  FieldX, 174, fieldWidth, 34)
  discard add(dlg, "BUTTON", "Alle Meldungen neu bewerten", DWORD(BS_PUSHBUTTON or WS_TABSTOP),
              FieldX, 212, 230, ButtonHeight, IdRerate)
  discard addHelp(dlg, "Übernimmt dafür die aktuellen Einstellungen und bewertet die neuesten Meldungen erneut.",
                  FieldX, 244, fieldWidth, 34)

  # Gelerntes Verhalten & Historie
  discard add(dlg, "BUTTON", " Gelerntes Verhalten && Historie ", DWORD(BS_GROUPBOX), 10, 298, groupWidth, 162)
  discard addLabel(dlg, "Mehr davon:", 322)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), FieldX, 326, fieldWidth, 36, IdBoost)
  discard addLabel(dlg, "Weniger davon:", 364)
  discard add(dlg, "STATIC", "", DWORD(SS_LEFT), FieldX, 368, fieldWidth, 36, IdSuppress)
  discard add(dlg, "BUTTON", "Klick-Verlauf löschen", DWORD(BS_PUSHBUTTON or WS_TABSTOP),
              LabelX, 414, 190, ButtonHeight, IdClearClicks)
  discard add(dlg, "BUTTON", "Gelernte Themen zurücksetzen", DWORD(BS_PUSHBUTTON or WS_TABSTOP),
              LabelX + 200, 414, 230, ButtonHeight, IdResetTopics)
  showTopics(dlg)

  discard addHelp(dlg, "", 14, 470, ClientWidth - 28, 18, IdStatus)
  discard add(dlg, "BUTTON", "OK", DWORD(BS_DEFPUSHBUTTON or WS_TABSTOP),
              ClientWidth - 10 - 90 - 8 - 84, ClientHeight - 10 - ButtonHeight, 84, ButtonHeight, IdOk)
  discard add(dlg, "BUTTON", "Abbrechen", DWORD(BS_PUSHBUTTON or WS_TABSTOP),
              ClientWidth - 10 - 90, ClientHeight - 10 - ButtonHeight, 90, ButtonHeight, IdCancel)
