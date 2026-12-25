## A small glass dialog asking for one line of text (a feed address, a folder name). OK runs `onOk` after the frame
## that shows `busyText` (the check may block); "" from it closes the dialog, anything else is shown as the reason.
import std/strutils
import winim/lean
import glassui/[glassdialog, imguilite]

const
  Width = 520'i32
  Height = 210'i32

proc ask*(owner: HWND, title, prompt, busyText: string, onOk: proc (value: string): string) =
  var value = toBuffer("", 1024)
  var status = ""
  var firstFrame = true
  let submit = proc (d: GlassDialog, entered: string) =
    status = busyText
    d.runAfterFrame(proc () =
      let problem = onOk(entered)
      if problem.len == 0: d.requestClose() else: status = problem)
  discard openGlassDialog(owner, title, Width, Height, 120, true, proc (d: GlassDialog) =
    let w = Width.float32
    cursor(20, 52); text(prompt)
    cursor(20, 82); itemWidth(w - 40)
    if firstFrame: focusNext(); firstFrame = false
    discard input("##value", value)
    let enterInField = itemEntered()   # Enter in the field is OK, as in any one-line dialog
    cursor(20, 118); help(status, w - 40)
    let y = Height.float32 - 46
    cursor(w - 14 - 90 - 8 - 84, y)
    if button("OK", 84, 32) or enterInField:
      let entered = fromBuffer(value).strip()
      if entered.len > 0: submit(d, entered)
    sameLine()
    if button("Cancel", 90, 32): d.requestClose())
