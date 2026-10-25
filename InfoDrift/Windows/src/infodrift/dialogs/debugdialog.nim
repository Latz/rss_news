## The "Debug Info" window in the glass style (glassui, Dear ImGui): a read-only snapshot of config file locations
## and per-feed fetch/backoff state, useful when a feed misbehaves. Modeless; the report is fetched when the window
## opens and again whenever the app calls `refreshDebugDialog`, and the list scrolls to its end so newly appended
## output is in view. "Copy" puts the report on the clipboard.

import std/strutils
import winim/lean
import ../../glassui/[glassdialog, imguilite]

const
  DLG_TITLE    = "InfoDrift Debug Info"
  ClientWidth  = 760'i32
  ClientHeight = 560'i32
  ListX        = 14'f32
  ListY        = 54'f32
  ListWidth    = 732'f32
  ListHeight   = 440'f32

var
  gGetInfo: proc(): string {.closure.}   # produces the report text on demand
  gDialog: GlassDialog                   # nil while closed; guards against a second window
  gText: string                          # the report as shown (CRs removed)
  gScrollToEnd: bool                     # scroll to the end on the next frame (new text)
  gStatus: string

proc loadText() =
  gText = gGetInfo().replace("\r", "")
  gScrollToEnd = true

proc refreshDebugDialog*() =
  ## Re-renders the debug window's content if it's currently open; a no-op otherwise. Called by the app after
  ## events that change what it reports (feed poll results, settings saved) so it doesn't go stale while open.
  if gDialog != nil and not gGetInfo.isNil:
    loadText()
    requestFrames(gDialog)

proc copyToClipboard(hwnd: HWND, text: string): bool =
  ## Puts `text` on the clipboard as Unicode text.
  let wide = newWideCString(text.replace("\n", "\r\n"))
  let bytes = (wide.len + 1) * sizeof(WCHAR)
  let memory = GlobalAlloc(GMEM_MOVEABLE, SIZE_T(bytes))
  if memory == 0: return false
  let target = GlobalLock(memory)
  if target == nil:
    discard GlobalFree(memory)
    return false
  copyMem(target, unsafeAddr wide[0], bytes)
  discard GlobalUnlock(memory)
  if OpenClipboard(hwnd) == 0:
    discard GlobalFree(memory)
    return false
  discard EmptyClipboard()
  result = SetClipboardData(CF_UNICODETEXT, memory) != 0
  if not result: discard GlobalFree(memory)   # the clipboard owns the memory only after a successful call
  discard CloseClipboard()

proc drawContents(dialog: GlassDialog) =
  if beginList("##report", ListX, ListY, ListWidth, ListHeight):
    textWrapped(gText, ListWidth - 36)
    if gScrollToEnd:
      scrollToEnd()
      gScrollToEnd = false
  endCard()
  cursor(18, ListY + ListHeight + 8); help(gStatus, ClientWidth.float32 - 36)
  let footerY = ClientHeight.float32 - 14 - 32
  cursor(14, footerY)
  if button("Copy", 90, 32):
    gStatus = if copyToClipboard(dialog.hwnd, gText): "Copied to the clipboard." else: "Could not copy."
  sameLine()
  if button("Refresh", 90, 32): refreshDebugDialog()
  cursor(ClientWidth.float32 - 14 - 90, footerY)
  if button("Close", 90, 32): dialog.requestClose()

proc showDebugDialog*(owner: HWND, getInfo: proc(): string {.closure.}) =
  ## Opens the window (modeless). `getInfo` is called whenever the text needs refreshing.
  if gDialog != nil:   # only one window at a time: bring the existing one to the front
    discard SetForegroundWindow(gDialog.hwnd)
    return
  gGetInfo = getInfo
  gStatus = ""
  loadText()
  gDialog = openGlassDialog(owner, DLG_TITLE, ClientWidth, ClientHeight, 40, false, drawContents,
                            onClosed = proc () = gDialog = nil)
