## The settings window (opened by the gear button): a small modal dialog of native controls for the AI integration.
## showAiSettings blocks in its own message loop until the dialog is closed.
import std/strutils
import winim/lean
import winim/inc/shellapi
import entitymesh/[config, aitest, platform]

const
  idProv = 101
  idEndpoint = 102
  idModel = 103
  idKey = 104
  idOn = 105
  idTest = 106
  idPrice = 107
  wmTestDone = WM_APP + 1
  cls = L"EntityMeshSettings"

var
  dlgDone, dlgOk: bool
  owner: HWND
  cProv, cEndpoint, cModel, cKey, cOn, cTest, cResult, dlgWnd: HWND
  dlgCfg: AiCfg
  testThread: Thread[AiCfg]
  testBusy: bool
  testMsg: string                                # written by the test thread before it posts wmTestDone
  testModels: seq[string]
  testProvider: string

proc getText(h: HWND): string =
  let n = int(GetWindowTextLengthW(h))
  if n == 0: return ""
  var buf = newSeq[uint16](n + 1)
  GetWindowTextW(h, cast[LPWSTR](addr buf[0]), int32(n + 1))
  $cast[LPWSTR](addr buf[0])

proc providerOf(): string = AiProviders[max(0, int(SendMessageW(cProv, CB_GETCURSEL, 0, 0)))]

proc currentCfg(): AiCfg =
  AiCfg(enabled: SendMessageW(cOn, BM_GETCHECK, 0, 0) == BST_CHECKED, provider: providerOf(),
        endpoint: getText(cEndpoint).strip(), model: getText(cModel).strip(), apiKey: getText(cKey).strip())

proc testMain(c: AiCfg) {.thread.} =
  {.cast(gcsafe).}:
    (testMsg, testModels) = testConnection(c)
    discard PostMessageW(dlgWnd, wmTestDone, 0, 0)

proc fillModels(models: seq[string], keep: string) =
  SendMessageW(cModel, CB_RESETCONTENT, 0, 0)
  for m in models: SendMessageW(cModel, CB_ADDSTRING, 0, cast[LPARAM](winstrConverterStringToLPWSTR(m)))
  SetWindowTextW(cModel, keep)

proc startTest() =
  if testBusy: return
  testBusy = true
  testProvider = providerOf()
  EnableWindow(cTest, FALSE)
  SetWindowTextW(cTest, "Testing…")
  SetWindowTextW(cResult, "")
  createThread(testThread, testMain, currentCfg())

proc finish(h: HWND, ok: bool) =
  if ok:
    dlgCfg = currentCfg()
    if dlgCfg.endpoint.len == 0: dlgCfg.endpoint = aiDefaultEndpoint(dlgCfg.provider)
  dlgOk = ok
  EnableWindow(owner, TRUE)                      # before the destroy, so the owner gets the focus back
  DestroyWindow(h)

proc dlgProc(h: HWND, msg: UINT, wp: WPARAM, lp: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_COMMAND:
    let id = int(LOWORD(wp))
    let code = int(HIWORD(wp))
    if id == IDOK: finish(h, true)
    elif id == IDCANCEL: finish(h, false)
    elif id == idTest: startTest()
    elif id == idPrice: discard ShellExecuteW(0, "open", aiPricingUrl(providerOf()), nil, nil, SW_SHOWNORMAL)
    elif id == idProv and code == CBN_SELCHANGE:
      # a provider switch swaps the endpoint / model only while they still hold the other one's defaults
      let p = providerOf()
      let ep = getText(cEndpoint).strip()
      var epDefault = ep.len == 0
      for q in AiProviders:
        if ep == aiDefaultEndpoint(q): epDefault = true
      if epDefault: SetWindowTextW(cEndpoint, aiDefaultEndpoint(p))
      fillModels(loadAiModels(p), "")                     # a model of the other provider is of no use
      SetWindowTextW(cResult, "")
    return 0
  of wmTestDone:
    joinThread(testThread)
    testBusy = false
    SetWindowTextW(cResult, testMsg)
    if testModels.len > 0:
      saveAiModels(testProvider, testModels)               # remembered for the next time the dialog opens
      if providerOf() == testProvider: fillModels(testModels, getText(cModel))
    SetWindowTextW(cTest, "Test connection")
    EnableWindow(cTest, TRUE)
    return 0
  of WM_CLOSE:
    finish(h, false)
    return 0
  of WM_DESTROY:
    dlgDone = true
    return 0
  else: discard
  DefWindowProcW(h, msg, wp, lp)

proc showAiSettings*(parent: HWND, cur: AiCfg, scale: float32): tuple[ok: bool, cfg: AiCfg] =
  ## Modal. ok = the user pressed OK (cfg is then the new configuration).
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(wc))
  wc.lpfnWndProc = dlgProc
  wc.hInstance = GetModuleHandleW(nil)
  wc.hCursor = LoadCursorW(0, IDC_ARROW)
  wc.hbrBackground = HBRUSH(COLOR_BTNFACE + 1)
  wc.lpszClassName = cls
  RegisterClassExW(addr wc)                      # fails harmlessly with "already exists" on later calls

  proc s(v: int): int32 = int32(float32(v) * scale)
  var rc = RECT(left: 0, top: 0, right: s(450), bottom: s(330))
  AdjustWindowRectEx(addr rc, WS_CAPTION or WS_SYSMENU, FALSE, WS_EX_DLGMODALFRAME)
  var pr: RECT
  GetWindowRect(parent, addr pr)
  let w = rc.right - rc.left
  let h = rc.bottom - rc.top
  let x = pr.left + ((pr.right - pr.left) - w) div 2
  let y = pr.top + ((pr.bottom - pr.top) - h) div 2
  owner = parent
  testBusy = false
  dlgDone = false
  dlgOk = false
  let dlg = CreateWindowExW(WS_EX_DLGMODALFRAME, cls, "Settings – AI", WS_CAPTION or WS_SYSMENU or WS_POPUP or WS_VISIBLE,
    x, y, w, h, parent, 0, wc.hInstance, nil)
  if dlg == 0: return (false, cur)
  dlgWnd = dlg
  let font = CreateFontW(-s(15), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, "Segoe UI")

  proc mk(cn, text: string, style: DWORD, id, x, y, w, hh: int, ex: DWORD = 0): HWND =
    result = CreateWindowExW(ex, cn, text, WS_CHILD or WS_VISIBLE or style, s(x), s(y), s(w), s(hh), dlg, HMENU(id),
                             wc.hInstance, nil)
    SendMessageW(result, WM_SETFONT, cast[WPARAM](font), 1)
  discard mk("STATIC", "Provider", 0, 0, 16, 24, 110, 20)
  discard mk("STATIC", "Endpoint", 0, 0, 16, 62, 110, 20)
  discard mk("STATIC", "Model", 0, 0, 16, 100, 110, 20)
  discard mk("STATIC", "API key", 0, 0, 16, 138, 110, 20)
  cProv = mk("COMBOBOX", "", WS_TABSTOP or CBS_DROPDOWNLIST, idProv, 130, 20, 300, 120)
  SendMessageW(cProv, CB_ADDSTRING, 0, cast[LPARAM](winstrConverterStringToLPWSTR("Anthropic (Claude)")))
  SendMessageW(cProv, CB_ADDSTRING, 0, cast[LPARAM](winstrConverterStringToLPWSTR("OpenAI-compatible")))
  SendMessageW(cProv, CB_ADDSTRING, 0, cast[LPARAM](winstrConverterStringToLPWSTR("Google Gemini")))
  SendMessageW(cProv, CB_ADDSTRING, 0, cast[LPARAM](winstrConverterStringToLPWSTR("Mistral")))
  SendMessageW(cProv, CB_SETCURSEL, WPARAM(max(0, AiProviders.find(cur.provider))), 0)
  cEndpoint = mk("EDIT", cur.endpoint, WS_TABSTOP or ES_AUTOHSCROLL, idEndpoint, 130, 58, 300, 24, WS_EX_CLIENTEDGE)
  cModel = mk("COMBOBOX", cur.model, WS_TABSTOP or CBS_DROPDOWN or CBS_AUTOHSCROLL or WS_VSCROLL, idModel, 130, 96, 266, 220)
  discard mk("BUTTON", "i", WS_TABSTOP or BS_PUSHBUTTON, idPrice, 404, 96, 26, 24)   # opens the provider's price list
  cKey = mk("EDIT", cur.apiKey, WS_TABSTOP or ES_AUTOHSCROLL or ES_PASSWORD, idKey, 130, 134, 300, 24, WS_EX_CLIENTEDGE)
  fillModels(loadAiModels(cur.provider), cur.model)
  cOn = mk("BUTTON", "Use AI to rate entities", WS_TABSTOP or BS_AUTOCHECKBOX, idOn, 130, 174, 300, 22)
  SendMessageW(cOn, BM_SETCHECK, WPARAM(if cur.enabled: BST_CHECKED else: BST_UNCHECKED), 0)
  cResult = mk("STATIC", "", 0, 0, 130, 206, 310, 36)
  discard mk("STATIC", "The key is stored encrypted for this Windows user (DPAPI) in settings.json.", 0, 0, 16, 252, 420, 18)
  cTest = mk("BUTTON", "Test connection", WS_TABSTOP or BS_PUSHBUTTON, idTest, 16, 282, 130, 28)
  discard mk("BUTTON", "OK", WS_TABSTOP or BS_DEFPUSHBUTTON, IDOK, 262, 282, 84, 28)
  discard mk("BUTTON", "Cancel", WS_TABSTOP or BS_PUSHBUTTON, IDCANCEL, 352, 282, 84, 28)

  EnableWindow(parent, FALSE)
  SetFocus(cEndpoint)
  var m: MSG
  while not dlgDone:
    let r = GetMessageW(addr m, 0, 0, 0)
    if r <= 0:
      if r == 0: PostQuitMessage(int32(m.wParam))   # WM_QUIT: pass it on to the main loop
      if not dlgDone:
        EnableWindow(parent, TRUE)
        DestroyWindow(dlg)
      break
    if IsDialogMessageW(dlg, addr m) == 0:
      TranslateMessage(addr m)
      DispatchMessageW(addr m)
  if testBusy: joinThread(testThread)             # a test still in flight (at most its 10 s timeout)
  testBusy = false
  DeleteObject(font)
  SetForegroundWindow(parent)
  if dlgOk: (true, dlgCfg) else: (false, cur)

proc showAiSettings*(cur: AiCfg, done: proc (ok: bool, cfg: AiCfg) {.nimcall.}) =
  ## The interface common/src/entitymesh/app.nim uses: modal, `done` is called when the dialog is closed.
  let (ok, cfg) = showAiSettings(gHwnd, cur, gScale)
  done(ok, cfg)
