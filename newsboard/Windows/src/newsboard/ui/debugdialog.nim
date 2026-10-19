## "Debug": a read-only snapshot of the program's state (feeds, AI, data files), opened from the settings window.
## The text is built by the caller when the window opens. Drawn in the glass style of the main window (glassdialog.nim).

import winim/lean
import newsboard/i18n
import glassui/[glassdialog, imguilite]

const
  ClientWidth = 640'i32
  ClientHeight = 530'i32
  TextWidth = ClientWidth.float32 - 28 - 12 - 18   # list width minus padding and scrollbar

var
  gOpen: bool
  gReport: string

proc drawContents(dialog: GlassDialog) =
  if beginList("##debugtext", 14, 50, ClientWidth.float32 - 28, ClientHeight.float32 - 50 - 14 - 32 - 10):
    cursor(10, 8); textWrapped(gReport, TextWidth)
  endCard()
  cursor(ClientWidth.float32 - 14 - 100, ClientHeight.float32 - 14 - 32)
  if button(tr("Close"), 100, 32): dialog.requestClose()

proc showDebugDialog*(owner: HWND, report: string) =
  if gOpen: return
  gOpen = true
  gReport = report
  discard openGlassDialog(owner, "Debug", ClientWidth, ClientHeight, 40, true,
                          drawContents, onClosed = proc () = gOpen = false)
