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
  ## Qt's window for one line of text.
  ## Input:  parent: the window it lies over (QWidget*); title, label, text: title, question and what is filled in
  ## Output: the text as UTF-8, the caller frees it with c_free; ok = false: cancelled
proc c_free(p: cstring) {.importc: "free", header: "<stdlib.h>".}
  ## Frees a string made by strdup.
  ## Input:  p: the string
  ## Output: none

proc ask*(owner: int, title, prompt, busyText: string, onOk: proc (value: string): string) =
  ## Asks for one line of text, again as long as it is not accepted.
  ## Input:  owner: the window it lies over; title, prompt: title and question; busyText: not used here; onOk: gets the text and
  ##         returns "" = accepted, else the problem to show
  ## Output: onOk called; nothing when the user cancels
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
