## Asks for one line of text (a feed address, a folder name, a new feed name): the Qt twin of
## reader2/Windows/src/reader2/askdlg.nim. OK runs `onOk`; "" from it closes the dialog, anything else is shown as the
## reason and the question is asked again with the text kept. `busyText` is not shown: the dialog waits for `onOk`.
##
## Input:  the owner window, title and question, and what to do with the text (onOk).
## Output: none; the entered text goes to onOk, on Cancel nothing happens.
import std/strutils

proc getText(parent: pointer, title, label, text: cstring, ok: ptr bool): cstring {.importcpp:
  "strdup(QInputDialog::getText((QWidget*)#, QString::fromUtf8(#), QString::fromUtf8(#), QLineEdit::Normal, QString::fromUtf8(#), #).toUtf8().constData())",
  header: "<QInputDialog>".}
proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}

proc ask*(owner: int, title, prompt, busyText: string, onOk: proc (value: string): string) =
  discard busyText
  var value = ""
  var problem = ""
  while true:
    var ok = false
    let label = if problem.len > 0: prompt & "\n\n" & problem else: prompt
    let answer = getText(cast[pointer](owner), title.cstring, label.cstring, value.cstring, addr ok)
    value = $answer
    c_free(answer)
    if not ok: return
    let entered = value.strip()
    if entered.len == 0: continue
    problem = onOk(entered)
    if problem.len == 0: return
