## A small message window with one OK button, in the glass style of the other dialogs (glassdialog.nim):
## for a result the reader must not overlook (e.g. a feed that could not be added). It blocks its owner
## until it is closed (OK button, Escape or the title bar button).

import winim/lean
import newsboard/i18n
import glassui/[glassdialog, imguilite]

const
  ClientWidth = 480'i32
  ClientHeight = 250'i32
  TextX = 24'f32
  TextWidth = ClientWidth.float32 - 2 * TextX

var
  gOpen: bool
  gHeading, gDetail: string

proc drawContents(dialog: GlassDialog) =
  cursor(TextX, 62); textWrapped(gHeading, TextWidth)
  if gDetail.len > 0:
    cursor(TextX, 122); textMuted(tr("Address"))
    cursor(TextX, 146); textWrapped(gDetail, TextWidth)
  cursor(ClientWidth.float32 - 14 - 84, ClientHeight.float32 - 14 - 32)
  if button("OK", 84, 32): dialog.requestClose()

proc showMessageDialog*(owner: HWND, title, heading, detail: string) =
  ## `heading`: the message itself; `detail`: what it is about (shown muted below, may be long and is wrapped).
  if gOpen: return
  gOpen = true
  gHeading = heading
  gDetail = detail
  discard openGlassDialog(owner, title, ClientWidth, ClientHeight, 120, true,
                          drawContents, onClosed = proc () = gOpen = false)
