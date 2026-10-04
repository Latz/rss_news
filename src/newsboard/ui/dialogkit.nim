## Small Win32 building blocks shared by the settings window and the advanced settings window:
## one layout grid, the fonts (normal and the smaller grey help text), control helpers, and the pure
## parts of the dialogs' state handling (provider choice, merging the edited values into a draft).

import std/strutils
import winim/lean
import ../config

const
  LabelX* = 20'i32           # labels: left column ...
  LabelWidth* = 120'i32
  FieldX* = 150'i32          # ... fields: right next to them
  EditHeight* = 26'i32
  ButtonHeight* = 28'i32
  DefaultBaseUrl* = "https://api.openai.com/v1"
  Providers* = ["OpenAI", "OpenAI-kompatibel (eigene URL)"]

var
  gFont*: HFONT              # Segoe UI 15 px: labels, fields, buttons
  gHelpFont*: HFONT          # Segoe UI 13 px, drawn grey: help texts under / next to fields
  gHelpControls: seq[HWND]   # the statics created by addHelp (coloured grey in WM_CTLCOLORSTATIC)

proc ensureFonts*() =
  if gFont == 0:
    gFont = CreateFontW(-15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                        CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, "Segoe UI")
  if gHelpFont == 0:
    gHelpFont = CreateFontW(-13, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                            CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH or FF_DONTCARE, "Segoe UI")

proc add*(parent: HWND, className, text: string, style: DWORD, x, y, width, height: int32, id: int = 0,
          exStyle: DWORD = 0): HWND =
  result = CreateWindowExW(exStyle, className, text, DWORD(WS_CHILD or WS_VISIBLE) or style, x, y, width, height,
                           parent, HMENU(id), GetModuleHandleW(nil), nil)
  discard SendMessageW(result, WM_SETFONT, WPARAM(gFont), LPARAM(TRUE))

proc addLabel*(parent: HWND, text: string, y: int32, x: int32 = LabelX, width: int32 = LabelWidth): HWND =
  ## A field label in the left column, vertically centred on a field starting at `y`.
  add(parent, "STATIC", text, DWORD(SS_LEFT), x, y + 4, width, 20)

proc addHelp*(parent: HWND, text: string, x, y, width, height: int32, id: int = 0): HWND =
  ## A help text: smaller font, grey (see ctlColorStatic).
  result = add(parent, "STATIC", text, DWORD(SS_LEFT), x, y, width, height, id)
  gHelpControls.add(result)   # before the font change below repaints it, so the paint asks for grey
  discard SendMessageW(result, WM_SETFONT, WPARAM(gHelpFont), LPARAM(TRUE))

proc forgetHelp*(parent: HWND) =
  ## Drops the help statics of a window that is being destroyed.
  var kept: seq[HWND]
  for control in gHelpControls:
    if GetParent(control) != parent: kept.add(control)
  gHelpControls = kept

proc ctlColorStatic*(deviceContext: HDC, control: HWND): LRESULT =
  ## WM_CTLCOLORSTATIC: help texts grey, everything else in the normal text colour, on the dialog background.
  discard SetBkMode(deviceContext, TRANSPARENT)
  discard SetTextColor(deviceContext, GetSysColor(if control in gHelpControls: COLOR_GRAYTEXT else: COLOR_WINDOWTEXT))
  LRESULT(GetSysColorBrush(COLOR_BTNFACE))

proc utf8Of(wide: seq[WCHAR], charCount: int): string =
  if charCount <= 0: return ""
  let byteCount = WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr wide[0]), charCount.int32, nil, 0, nil, nil)
  if byteCount <= 0: return ""
  result = newString(byteCount)
  discard WideCharToMultiByte(CP_UTF8, 0, cast[LPCWSTR](unsafeAddr wide[0]), charCount.int32,
                              cast[LPSTR](addr result[0]), byteCount, nil, nil)

proc textOf*(dlg: HWND, id: int): string =
  let control = GetDlgItem(dlg, id.int32)
  let charCount = GetWindowTextLengthW(control)
  var buffer = newSeq[WCHAR](charCount + 1)
  discard GetWindowTextW(control, cast[LPWSTR](addr buffer[0]), charCount + 1)
  utf8Of(buffer, charCount).strip()

proc addItem*(combo: HWND, text: string) =
  ## Appends an entry to a combo box. (The text must be passed as a pointer to its UTF-16 characters;
  ## `cast[LPARAM](newWideCString(...))` passed the wrong address and silently added nothing.)
  let wide = +$text
  discard SendMessageW(combo, CB_ADDSTRING, 0, cast[LPARAM](&wide))

proc setText*(dlg: HWND, id: int, text: string) =
  discard SetWindowTextW(GetDlgItem(dlg, id.int32), text)

proc checked*(dlg: HWND, id: int): bool =
  SendMessageW(GetDlgItem(dlg, id.int32), BM_GETCHECK, 0, 0) == BST_CHECKED

proc setChecked*(control: HWND, on: bool) =
  discard SendMessageW(control, BM_SETCHECK, if on: BST_CHECKED else: BST_UNCHECKED, 0)

proc showKeyPlain*(keyField: HWND, plain: bool) =
  ## The API key as dots (default) or in plain text.
  discard SendMessageW(keyField, EM_SETPASSWORDCHAR, if plain: 0 else: WPARAM(0x2022), 0)
  discard InvalidateRect(keyField, nil, TRUE)

proc windowSizeFor*(clientWidth, clientHeight: int32, style, exStyle: DWORD): tuple[width, height: int32] =
  ## Outer window size for a wanted client area (caption and borders added).
  var rect = RECT(left: 0, top: 0, right: clientWidth, bottom: clientHeight)
  discard AdjustWindowRectEx(addr rect, style, FALSE, exStyle)
  (rect.right - rect.left, rect.bottom - rect.top)

# -- pure state handling (unit-tested) ------------------------------------------------

proc providerIndexFor*(baseUrl: string): int =
  ## 0 = OpenAI (the official endpoint or nothing set), 1 = another OpenAI-compatible endpoint.
  let normalized = baseUrl.strip().strip(chars = {'/'}).toLowerAscii()
  if normalized.len == 0 or normalized.startsWith("https://api.openai.com"): 0 else: 1

type MainValues* = object
  ## What the main settings window edits; everything else comes from the draft unchanged.
  enabled*, useClicks*: bool
  apiKey*, model*, interests*: string
  minScore*: int
  preferredCategories*: seq[string]

proc mergeDraft*(draft: AiSettings, main: MainValues): AiSettings =
  ## The settings to save: the draft (initial values plus what the advanced window applied) with the
  ## main window's fields on top. Fields no dialog shows (batch size, timeouts, embeddings, ...) stay.
  result = draft
  result.enabled = main.enabled
  result.useClicks = main.useClicks
  result.apiKey = main.apiKey
  result.model = main.model
  result.interests = main.interests
  result.minScore = clamp(main.minScore, 0, 10)
  result.preferredCategories = main.preferredCategories
